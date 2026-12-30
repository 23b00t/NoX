//! nox-bus-bridge (VM): the VM's apps use its own session bus (portals such
//! as ScreenCast hand over file descriptors, which no relayed bus can carry),
//! while notifications and the tray stay in dom0, on its filtered bus
//! (`/tmp/ssh_dbus.sock`, dom0's xdg-dbus-proxy decides what passes).
//!
//! - Imported (dom0 → VM): the bridge owns `org.freedesktop.Notifications`
//!   and the StatusNotifierWatcher names on the local bus and passes every
//!   call to dom0's bus, the answers and these services' signals back.
//! - Exported (VM → dom0): when an app registers a tray item with the
//!   watcher, the bridge opens a connection of its own to dom0's bus for it,
//!   owns `org.kde.StatusNotifierItem-<pid>-<n>` there (the names dom0's
//!   proxy lets VMs own), registers that name with dom0's watcher and passes
//!   dom0's calls (properties, Activate, the dbusmenu) to the app and the
//!   app's signals to dom0. When the app leaves the local bus, its item goes.
//!
//! Messages are copied as they are (header fields rewritten, body bytes
//! unchanged); file descriptors are not passed.
//!
//! `nox-bus-bridge <local address> <dom0 address>`; ends when either bus
//! goes, systemd starts it again.

use std::collections::HashMap;
use std::process::ExitCode;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_lite::{future, stream, StreamExt};
use zbus::connection::Builder;
use zbus::fdo::DBusProxy;
use zbus::message::{Flags, Message, Type};
use zbus::zvariant::{ObjectPath, Structure, Value};
use zbus::{Connection, MatchRule, MessageStream, Result};

const NOTIFICATIONS: &str = "org.freedesktop.Notifications";
const KDE_WATCHER: &str = "org.kde.StatusNotifierWatcher";
const FDO_WATCHER: &str = "org.freedesktop.StatusNotifierWatcher";
const IMPORTED: [&str; 3] = [NOTIFICATIONS, KDE_WATCHER, FDO_WATCHER];
const ITEM_PATH: &str = "/StatusNotifierItem";
/// Callers give up after 25 s (the D-Bus default)
const ANSWER_TIMEOUT: Duration = Duration::from_secs(60);

fn failure(text: &str) -> zbus::Error {
    zbus::Error::Failure(text.into())
}

/// The same body, raw
fn with_body(builder: zbus::message::Builder<'_>, msg: &Message) -> Result<Message> {
    let body = msg.body();
    let signature = body.signature().clone();
    // SAFETY: the bytes and signature come from a message that was valid
    unsafe { builder.build_raw_body(body.data().bytes(), signature, Vec::new()) }
}

async fn reply_error(conn: &Connection, call: &Message, text: &str) {
    if let Err(e) = conn
        .reply_error(&call.header(), "org.freedesktop.DBus.Error.Failed", &text)
        .await
    {
        eprintln!("nox-bus-bridge: error reply: {e}");
    }
}

/// Passes the call `call`, which came in on `from`, to `destination` on `to`;
/// the answer goes back as soon as it is there
async fn forward(
    call: &Message,
    from: &Connection,
    to: &Connection,
    destination: &str,
    path: &str,
) -> Result<()> {
    let header = call.header();
    let member = header
        .member()
        .ok_or_else(|| failure("call without member"))?;
    let mut copy =
        Message::method_call(ObjectPath::try_from(path)?, member)?.destination(destination)?;
    if let Some(interface) = header.interface() {
        copy = copy.interface(interface)?;
    }
    let no_reply = call
        .primary_header()
        .flags()
        .contains(Flags::NoReplyExpected);
    if no_reply {
        copy = copy.with_flags(Flags::NoReplyExpected)?;
    }
    send_call(with_body(copy, call)?, call, from, to, no_reply).await
}

/// Sends `copy` on `to` and its answer back on `from` as the answer to `call`
async fn send_call(
    copy: Message,
    call: &Message,
    from: &Connection,
    to: &Connection,
    no_reply: bool,
) -> Result<()> {
    // Before sending: the answer may come right away
    let mut messages = MessageStream::from(to);
    to.send(&copy).await?;
    if no_reply {
        return Ok(());
    }
    let (call, from) = (call.clone(), from.clone());
    let answer = async move {
        let serial = copy.primary_header().serial_num();
        while let Some(Ok(msg)) = messages.next().await {
            if msg.header().reply_serial() != Some(serial) {
                continue;
            }
            let sent = async {
                let header = call.header();
                let reply = match msg.header().error_name() {
                    Some(name) => Message::error(&header, name)?,
                    None => Message::method_return(&header)?,
                };
                from.send(&with_body(reply, &msg)?).await
            };
            if let Err(e) = sent.await {
                eprintln!("nox-bus-bridge: answer: {e}");
            }
            break;
        }
    };
    let timeout = async {
        async_io::Timer::after(ANSWER_TIMEOUT).await;
    };
    to.executor()
        .spawn(future::or(answer, timeout), "answer")
        .detach();
    Ok(())
}

/// A copy of a signal, broadcast on `to`
async fn copy_signal(signal: &Message, to: &Connection, path: &str) -> Result<()> {
    let header = signal.header();
    let (Some(interface), Some(member)) = (header.interface(), header.member()) else {
        return Err(failure("incomplete signal"));
    };
    let copy = Message::signal(ObjectPath::try_from(path)?, interface, member)?;
    to.send(&with_body(copy, signal)?).await
}

/// The imported service a local call means: GDBus proxies call the name's
/// owner, the bridge's unique name, then path and interface tell
fn service_for(call: &Message) -> Option<&'static str> {
    let header = call.header();
    let destination = header.destination()?.as_str();
    if !destination.starts_with(':') {
        return IMPORTED.into_iter().find(|s| *s == destination);
    }
    match header.path()?.as_str() {
        "/org/freedesktop/Notifications" => Some(NOTIFICATIONS),
        "/StatusNotifierWatcher" => {
            // org.freedesktop.DBus.Properties names the interface as its
            // first argument
            let body = call.body();
            let named = body.deserialize::<Structure>().is_ok_and(
                |s| matches!(s.fields().first(), Some(Value::Str(i)) if i.as_str() == FDO_WATCHER),
            );
            let fdo = named
                || header
                    .interface()
                    .is_some_and(|i| i.as_str() == FDO_WATCHER);
            Some(if fdo { FDO_WATCHER } else { KDE_WATCHER })
        }
        _ => None,
    }
}

#[derive(Clone)]
struct Bridge {
    local: Connection,
    remote: Connection,
    remote_address: String,
    /// Exported tray items: the app's bus name and object path to the name
    /// in dom0
    items: Arc<Mutex<HashMap<(String, String), String>>>,
}

enum Event {
    /// dom0 calls the item
    Call(Message),
    /// The app sends a signal
    Signal(Message),
    /// The app or the item's connection to dom0 is gone
    End,
}

impl Bridge {
    /// The local apps' calls to the imported services
    async fn serve_apps(&self, mut messages: MessageStream) -> Result<()> {
        while let Some(Ok(call)) = messages.next().await {
            if call.message_type() != Type::MethodCall {
                continue;
            }
            let result = match service_for(&call) {
                Some(service) => self.import_call(&call, service).await,
                None => Err(failure("nox-bus-bridge forwards only its names")),
            };
            if let Err(e) = result {
                eprintln!("nox-bus-bridge: to dom0: {e}");
                reply_error(&self.local, &call, &e.to_string()).await;
            }
        }
        Err(failure("the VM's bus is gone"))
    }

    async fn import_call(&self, call: &Message, service: &str) -> Result<()> {
        let header = call.header();
        let path = header
            .path()
            .ok_or_else(|| failure("call without path"))?
            .as_str();
        if service != NOTIFICATIONS
            && header.member().map(|m| m.as_str()) == Some("RegisterStatusNotifierItem")
        {
            // dom0's watcher gets the item's name there
            let name = self.export_item(call).await?;
            let copy =
                Message::method_call(ObjectPath::try_from(path)?, "RegisterStatusNotifierItem")?
                    .destination(service)?
                    .interface(service)?
                    .build(&name)?;
            return send_call(copy, call, &self.local, &self.remote, false).await;
        }
        forward(call, &self.local, &self.remote, service, path).await
    }

    /// An app registers a tray item: a connection to dom0 that owns a name
    /// for it. Returns that name.
    async fn export_item(&self, call: &Message) -> Result<String> {
        let sender = call.header().sender().map(|s| s.to_string());
        let sender = sender.ok_or_else(|| failure("no sender"))?;
        let arg: String = call.body().deserialize()?;
        // The argument is a bus name (well-known or unique) or, from some
        // libraries, an object path at the sender
        let (name, path) = if arg.starts_with('/') {
            (sender, arg)
        } else {
            (arg, ITEM_PATH.to_owned())
        };
        let key = (name.clone(), path.clone());
        // Registered again (after the watcher restarted): the item it has
        if let Some(remote_name) = self.items.lock().unwrap().get(&key) {
            return Ok(remote_name.clone());
        }

        let dbus = DBusProxy::new(&self.local).await?;
        let gone = dbus
            .receive_name_owner_changed_with_args(&[(0, name.as_str()), (2, "")])
            .await?;
        // Signals carry the unique name of a well-known name's owner
        let owner = dbus.get_name_owner(name.as_str().try_into()?).await?;
        let rule = MatchRule::builder()
            .msg_type(Type::Signal)
            .sender(owner.as_str().to_owned())?
            .build();
        let signals = MessageStream::for_match_rule(rule, &self.local, None).await?;
        let conn = Builder::address(self.remote_address.as_str())?
            .build()
            .await?;
        // Before the name: calls for it may come right away
        let calls = MessageStream::from(&conn);
        // The connection's own unique name makes the number unique
        let n = conn
            .unique_name()
            .and_then(|u| u.rsplit('.').next())
            .unwrap_or("0");
        let remote_name = format!("org.kde.StatusNotifierItem-{}-{n}", std::process::id());
        conn.request_name(remote_name.as_str()).await?;
        self.items
            .lock()
            .unwrap()
            .insert(key.clone(), remote_name.clone());

        let events = calls
            .map(|m| m.map_or(Event::End, Event::Call))
            .chain(stream::once(Event::End))
            .or(signals.map(|m| m.map_or(Event::End, Event::Signal)))
            .or(gone.map(|_| Event::End));
        let bridge = self.clone();
        let item = async move {
            if let Err(e) = bridge.serve_item(events, &conn, &owner, &path).await {
                eprintln!("nox-bus-bridge: tray item {}: {e}", key.0);
            }
            bridge.items.lock().unwrap().remove(&key);
            // The name goes with it: dom0's watcher drops the item
            let _ = conn.close().await;
        };
        self.local.executor().spawn(item, "item").detach();
        Ok(remote_name)
    }

    /// dom0's calls to the app, the app's signals to dom0. dom0 finds the
    /// item at the usual path, the app may use another
    async fn serve_item(
        &self,
        events: impl stream::Stream<Item = Event>,
        conn: &Connection,
        owner: &str,
        item_path: &str,
    ) -> Result<()> {
        let mut events = std::pin::pin!(events);
        while let Some(event) = events.next().await {
            match event {
                Event::Call(msg) if msg.message_type() == Type::MethodCall => {
                    let header = msg.header();
                    let path = match header.path().map(|p| p.as_str()) {
                        Some(ITEM_PATH) | None => item_path,
                        Some(p) => p,
                    };
                    if let Err(e) = forward(&msg, conn, &self.local, owner, path).await {
                        reply_error(conn, &msg, &e.to_string()).await;
                    }
                }
                Event::Call(_) => {}
                Event::Signal(msg) => {
                    let header = msg.header();
                    let path = match header.path().map(|p| p.as_str()) {
                        Some(p) if p != item_path => p,
                        _ => ITEM_PATH,
                    };
                    copy_signal(&msg, conn, path).await?;
                }
                Event::End => break,
            }
        }
        Ok(())
    }

    /// The imported services' signals (notification closed or clicked,
    /// watcher changes) to the local apps
    async fn serve_dom0(&self, mut messages: MessageStream) -> Result<()> {
        while let Some(Ok(msg)) = messages.next().await {
            let header = msg.header();
            let from_bus = header
                .interface()
                .is_some_and(|i| i.as_str() == "org.freedesktop.DBus");
            if msg.message_type() == Type::Signal && !from_bus {
                if let Some(path) = header.path() {
                    copy_signal(&msg, &self.local, path.as_str()).await?;
                }
            }
        }
        Err(failure("dom0's bus is gone"))
    }
}

async fn run(local_address: &str, remote_address: &str) -> Result<()> {
    let local = Builder::address(local_address)?.build().await?;
    let remote = Builder::address(remote_address)?.build().await?;
    // Streams before any name or match rule: nothing gets lost
    let from_apps = MessageStream::from(&local);
    let from_dom0 = MessageStream::from(&remote);

    let dbus = DBusProxy::new(&remote).await?;
    for name in IMPORTED {
        let rule = MatchRule::builder().msg_type(Type::Signal).sender(name)?;
        dbus.add_match_rule(rule.build()).await?;
        local.request_name(name).await?;
    }
    let bridge = Bridge {
        local,
        remote,
        remote_address: remote_address.to_owned(),
        items: Arc::default(),
    };
    future::or(bridge.serve_apps(from_apps), bridge.serve_dom0(from_dom0)).await
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [local, remote] = args.as_slice() else {
        eprintln!("usage: nox-bus-bridge <local address> <dom0 address>");
        return ExitCode::from(2);
    };
    if let Err(e) = zbus::block_on(run(local, remote)) {
        eprintln!("nox-bus-bridge: {e}");
    }
    ExitCode::FAILURE
}
