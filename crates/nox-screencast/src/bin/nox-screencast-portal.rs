//! nox-screencast-portal (VM): an xdg-desktop-portal backend for
//! `org.freedesktop.impl.portal.ScreenCast` (bus name
//! `org.freedesktop.impl.portal.desktop.nox`). The VM has no screen of its
//! own: on `Start` it asks dom0 over the relay socket, dom0 lets the user
//! pick a window or an output (rofi) and sends that picture as an H.264
//! stream on the same connection. The receiver (a program that reads the
//! stream on stdin, offers it as a PipeWire video source and prints that
//! node's id on stdout) turns it into the stream the app gets.
//!
//! Protocol on the socket: the VM writes `screencast <app id> <types>\n`;
//! dom0 answers one line, `ok <window|monitor>`, `cancel` or `error <text>`,
//! and after `ok` the H.264 byte stream follows. Closing the connection on
//! either side ends the share.
//!
//! `nox-screencast-portal <socket> <receiver>`

use std::collections::HashMap;
use std::io::{Read, Write};
use std::os::fd::OwnedFd;
use std::os::unix::net::UnixStream;
use std::process::{ExitCode, Stdio};

use async_process::{Child, Command};
use futures_lite::{io::BufReader, AsyncBufReadExt, StreamExt};
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{OwnedObjectPath, OwnedValue, Value};
use zbus::{interface, Connection, ObjectServer, Task};

const BUS_NAME: &str = "org.freedesktop.impl.portal.desktop.nox";
const PATH: &str = "/org/freedesktop/portal/desktop";
// Portal response codes
const SUCCESS: u32 = 0;
const CANCELLED: u32 = 1;
const OTHER: u32 = 2;
// Source types (bit mask)
const MONITOR: u32 = 1;
const WINDOW: u32 = 2;
// Cursor modes: the cursor is part of the picture (dom0 casts it embedded)
const CURSOR_EMBEDDED: u32 = 2;

type Options = HashMap<String, OwnedValue>;

/// A session object on the bus; removing it ends its share
struct Session {
    /// Source types the app asked for (SelectSources)
    types: u32,
    /// Waits for the receiver's end; dropping it kills the receiver, which
    /// closes the connection to dom0
    share: Option<Task<()>>,
}

#[interface(name = "org.freedesktop.impl.portal.Session")]
impl Session {
    async fn close(
        &self,
        #[zbus(object_server)] server: &ObjectServer,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) {
        let _ = server.remove::<Session, _>(emitter.path()).await;
    }

    #[zbus(signal)]
    async fn closed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        1
    }
}

/// dom0's answer to a request: the connection with the stream and the source
/// type, or None if the user cancelled
fn ask_dom0(socket: &str, app_id: &str, types: u32) -> Result<Option<(UnixStream, u32)>, String> {
    // dom0 takes only [A-Za-z0-9._?-], 1 to 64 of them
    let allowed = |c: char| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_');
    let mut app = app_id.replace(|c| !allowed(c), "?");
    app.truncate(64);
    if app.is_empty() {
        app = "unknown".into();
    }
    let mut conn = UnixStream::connect(socket).map_err(|e| format!("{socket}: {e}"))?;
    writeln!(conn, "screencast {app} {types}").map_err(|e| format!("request: {e}"))?;
    // Unbuffered: what follows the line belongs to the receiver
    #[allow(clippy::unbuffered_bytes)]
    let line = (&conn).bytes().map_while(Result::ok);
    let line: Vec<u8> = line.take_while(|b| *b != b'\n').take(256).collect();
    let source_type = match line.as_slice() {
        b"ok window" => WINDOW,
        b"ok monitor" => MONITOR,
        b"cancel" => return Ok(None),
        other => return Err(format!("dom0: {}", String::from_utf8_lossy(other))),
    };
    // The portal frontend refuses a type the app did not ask for
    if source_type & types == 0 {
        return Err(format!("dom0 sent type {source_type}, asked for {types}"));
    }
    Ok(Some((conn, source_type)))
}

struct ScreenCast {
    socket: String,
    receiver: String,
}

impl ScreenCast {
    /// Starts the receiver on the stream; it prints the id once its node exists
    async fn receive(&self, stream: UnixStream) -> Result<(Child, u32), String> {
        let mut child = Command::new(&self.receiver)
            .stdin(Stdio::from(OwnedFd::from(stream)))
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .map_err(|e| format!("{}: {e}", self.receiver))?;
        let mut lines = BufReader::new(child.stdout.take().expect("piped stdout")).lines();
        match lines.next().await {
            Some(Ok(id)) => match id.parse() {
                Ok(node) => Ok((child, node)),
                Err(_) => Err(format!("receiver: {id}")),
            },
            _ => Err("receiver ended without a node".into()),
        }
    }

    async fn start_share(
        &self,
        conn: &Connection,
        handle: OwnedObjectPath,
        app_id: String,
    ) -> Result<Option<Options>, String> {
        let gone = |e: zbus::Error| format!("session: {e}");
        let server = conn.object_server();
        let session = server
            .interface::<_, Session>(&handle)
            .await
            .map_err(gone)?;
        let (socket, types) = (self.socket.clone(), session.get().await.types);
        let answer = blocking::unblock(move || ask_dom0(&socket, &app_id, types)).await?;
        let Some((stream, source_type)) = answer else {
            return Ok(None);
        };
        let (mut child, node) = self.receive(stream).await?;
        // Closed meanwhile: the receiver goes with `child`
        let session = server
            .interface::<_, Session>(&handle)
            .await
            .map_err(gone)?;
        let conn2 = conn.clone();
        // The receiver ends when dom0 stops the cast or the stream breaks:
        // the frontend hears that the session is over, so the app stops too
        let ended = async move {
            let _ = child.status().await;
            if let Ok(emitter) = SignalEmitter::new(&conn2, &handle) {
                let _ = Session::closed(&emitter).await;
            }
            let _ = conn2.object_server().remove::<Session, _>(&handle).await;
        };
        session.get_mut().await.share = Some(conn.executor().spawn(ended, "share"));

        let props = HashMap::from([("source_type", Value::from(source_type))]);
        let streams = OwnedValue::try_from(Value::from(vec![(node, props)]));
        let streams = streams.map_err(|e| e.to_string())?;
        Ok(Some(Options::from([("streams".into(), streams)])))
    }
}

#[interface(name = "org.freedesktop.impl.portal.ScreenCast")]
impl ScreenCast {
    async fn create_session(
        &self,
        _handle: OwnedObjectPath,
        session_handle: OwnedObjectPath,
        _app_id: String,
        _options: Options,
        #[zbus(object_server)] server: &ObjectServer,
    ) -> (u32, Options) {
        let session = Session {
            types: MONITOR | WINDOW,
            share: None,
        };
        let added = server.at(&session_handle, session).await;
        let code = if added.is_ok() { SUCCESS } else { OTHER };
        (code, Options::new())
    }

    /// dom0 decides what is shared; the choice happens at Start
    async fn select_sources(
        &self,
        _handle: OwnedObjectPath,
        session_handle: OwnedObjectPath,
        _app_id: String,
        options: Options,
        #[zbus(object_server)] server: &ObjectServer,
    ) -> (u32, Options) {
        let Ok(session) = server.interface::<_, Session>(&session_handle).await else {
            return (OTHER, Options::new());
        };
        let types = options.get("types").and_then(|v| u32::try_from(v).ok());
        if let Some(types @ 1..) = types.map(|t| t & (MONITOR | WINDOW)) {
            session.get_mut().await.types = types;
        }
        (SUCCESS, Options::new())
    }

    async fn start(
        &self,
        _handle: OwnedObjectPath,
        session_handle: OwnedObjectPath,
        app_id: String,
        _parent_window: String,
        _options: Options,
        #[zbus(connection)] conn: &Connection,
    ) -> (u32, Options) {
        match self.start_share(conn, session_handle, app_id).await {
            Ok(Some(results)) => (SUCCESS, results),
            Ok(None) => (CANCELLED, Options::new()),
            Err(e) => {
                eprintln!("nox-screencast-portal: {e}");
                (OTHER, Options::new())
            }
        }
    }

    #[zbus(property)]
    fn available_source_types(&self) -> u32 {
        MONITOR | WINDOW
    }

    #[zbus(property)]
    fn available_cursor_modes(&self) -> u32 {
        CURSOR_EMBEDDED
    }

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        5
    }
}

async fn run(socket: String, receiver: String) -> zbus::Result<()> {
    let conn = zbus::connection::Builder::session()?
        .serve_at(PATH, ScreenCast { socket, receiver })?
        .name(BUS_NAME)?
        .build()
        .await?;
    conn.closed().await;
    Err(zbus::Error::Failure("the session bus is gone".into()))
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [socket, receiver] = args.as_slice() else {
        eprintln!("usage: nox-screencast-portal <socket> <receiver>");
        return ExitCode::from(2);
    };
    if let Err(e) = zbus::block_on(run(socket.clone(), receiver.clone())) {
        eprintln!("nox-screencast-portal: {e}");
    }
    ExitCode::FAILURE
}
