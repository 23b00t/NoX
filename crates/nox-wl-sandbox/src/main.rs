//! nox-wl-sandbox: a restricted Wayland socket for one VM's wprsc.
//!
//! Asks the compositor (wp_security_context_manager_v1) to accept clients on
//! a new listening socket and to mark them as sandboxed: engine "nox", app
//! id "nox-<vm>", instance id "<vm>". niri then hides the privileged globals
//! (data control, layer shell, virtual keyboard/pointer, screencopy, foreign
//! toplevel, output management, input method, ...) from them. wprsc gets
//! only this socket (dom0/tools/vm-gui.nix).
//!
//! The socket appears atomically (bound under a temporary name, renamed
//! after the compositor took it). The compositor serves it until the write
//! end of the close pipe closes, that is until this process exits; it exits
//! when the compositor goes away.
//!
//! Usage: nox-wl-sandbox --socket <path> --vm <name>

use std::os::fd::AsFd;
use std::os::unix::net::UnixListener;
use std::process::ExitCode;

use wayland_client::globals::{registry_queue_init, GlobalListContents};
use wayland_client::protocol::wl_registry;
use wayland_client::{Connection, Dispatch, QueueHandle};
use wayland_protocols::wp::security_context::v1::client::{
    wp_security_context_manager_v1::WpSecurityContextManagerV1,
    wp_security_context_v1::WpSecurityContextV1,
};

struct State;

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &wl_registry::WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<WpSecurityContextManagerV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &WpSecurityContextManagerV1,
        _: <WpSecurityContextManagerV1 as wayland_client::Proxy>::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<WpSecurityContextV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &WpSecurityContextV1,
        _: <WpSecurityContextV1 as wayland_client::Proxy>::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

/// A VM name as the registry allows it (also keeps the ids printable)
fn valid_vm(vm: &str) -> bool {
    !vm.is_empty()
        && vm.len() <= 64
        && vm
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

fn parse_args() -> Result<(String, String), String> {
    let mut socket = None;
    let mut vm = None;
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--socket" => socket = args.next(),
            "--vm" => vm = args.next(),
            _ => return Err(format!("unknown argument: {arg}")),
        }
    }
    match (socket, vm) {
        (Some(s), Some(v)) if valid_vm(&v) => Ok((s, v)),
        (Some(_), Some(v)) => Err(format!("invalid VM name: {v}")),
        _ => Err("usage: nox-wl-sandbox --socket <path> --vm <name>".into()),
    }
}

fn run(socket: &str, vm: &str) -> Result<(), String> {
    let conn = Connection::connect_to_env().map_err(|e| format!("compositor: {e}"))?;
    let (globals, mut queue) =
        registry_queue_init::<State>(&conn).map_err(|e| format!("registry: {e}"))?;
    let qh = queue.handle();
    let manager: WpSecurityContextManagerV1 = globals
        .bind(&qh, 1..=1, ())
        .map_err(|e| format!("compositor has no wp_security_context_manager_v1: {e}"))?;

    let tmp = format!("{socket}.tmp");
    let _ = std::fs::remove_file(&tmp);
    let listener = UnixListener::bind(&tmp).map_err(|e| format!("bind {tmp}: {e}"))?;
    // The compositor polls the read end; this process keeps the write end
    let (close_r, close_w) = std::io::pipe().map_err(|e| format!("pipe: {e}"))?;

    let ctx = manager.create_listener(listener.as_fd(), close_r.as_fd(), &qh, ());
    ctx.set_sandbox_engine("nox".into());
    ctx.set_app_id(format!("nox-{vm}"));
    ctx.set_instance_id(vm.into());
    ctx.commit();
    ctx.destroy();
    manager.destroy();
    queue
        .roundtrip(&mut State)
        .map_err(|e| format!("security context refused: {e}"))?;
    // The compositor holds its own copies now
    drop(listener);
    drop(close_r);
    std::fs::rename(&tmp, socket).map_err(|e| format!("rename to {socket}: {e}"))?;

    // Until the compositor ends the connection (niri restarted or gone)
    let result = loop {
        if let Err(e) = queue.blocking_dispatch(&mut State) {
            break format!("compositor connection ended: {e}");
        }
    };
    let _ = std::fs::remove_file(socket);
    drop(close_w);
    Err(result)
}

fn main() -> ExitCode {
    let (socket, vm) = match parse_args() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("nox-wl-sandbox: {e}");
            return ExitCode::from(2);
        }
    };
    match run(&socket, &vm) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("nox-wl-sandbox: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::valid_vm;

    #[test]
    fn vm_names() {
        assert!(valid_vm("chat"));
        assert!(valid_vm("sys-net"));
        assert!(!valid_vm(""));
        assert!(!valid_vm("Chat"));
        assert!(!valid_vm("a/b"));
        assert!(!valid_vm(&"a".repeat(65)));
    }
}
