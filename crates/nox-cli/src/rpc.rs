//! dom0's calls of a domain's fixed rpc services (`nox-rpc --dom0 <service>
//! <vm>`, through nox-relay): usb, usbip, pull, ping, lan, dns, printers, send.
//! The answers come from the domain: untrusted, callers check every field.

use std::io::Read;
use std::process::{Command, Stdio};

/// usb/usbip commands: binding or attaching a device takes seconds
const COMMAND_SECS: u32 = 30;

/// `nox-rpc --dom0 <service> <vm>` with `input` on stdin, killed after
/// `secs` seconds (coreutils `timeout`, as the scripts did; every call has
/// one: a domain that accepts and never answers must not hang nox); its
/// stdout if it exited 0
pub fn call(service: &str, vm: &str, input: &[u8], secs: u32) -> Option<Vec<u8>> {
    let mut child = Command::new("timeout")
        .args([&secs.to_string(), "nox-rpc"])
        .args(["--dom0", service, vm])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdin = child.stdin.take()?;
    let input = input.to_vec();
    // A writer thread: a long answer must not block on a full stdin pipe
    let writer = std::thread::spawn(move || {
        let _ = crate::sys::write_child(&mut stdin, &input);
    });
    let mut out = Vec::new();
    child.stdout.take()?.read_to_end(&mut out).ok()?;
    let _ = writer.join();
    child.wait().ok()?.success().then_some(out)
}

/// The command protocol of the `usb` and `usbip` services: the command as
/// the first line in, the answer, then `exit <rc>` as the last line out.
/// (answer, rc); None if the domain does not answer that way, or not within
/// COMMAND_SECS
pub fn command(vm: &str, service: &str, line: &str) -> Option<(String, i32)> {
    let out = call(service, vm, format!("{line}\n").as_bytes(), COMMAND_SECS)?;
    parse_command_answer(&String::from_utf8_lossy(&out))
}

/// (answer without the `exit` line, rc); trailing newlines don't count
pub fn parse_command_answer(out: &str) -> Option<(String, i32)> {
    let out = out.trim_end_matches('\n');
    let (body, last) = match out.rsplit_once('\n') {
        Some((b, l)) => (b, l),
        None => ("", out),
    };
    let rc = last.strip_prefix("exit ")?;
    if rc.is_empty() || !rc.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some((body.to_string(), rc.parse().ok()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_answers() {
        assert_eq!(
            parse_command_answer("1-2 046d:c52b 2 0 Receiver\nexit 0\n"),
            Some(("1-2 046d:c52b 2 0 Receiver".into(), 0))
        );
        assert_eq!(parse_command_answer("exit 3"), Some((String::new(), 3)));
        assert_eq!(
            parse_command_answer("a\nb\nexit 1\n\n"),
            Some(("a\nb".into(), 1))
        );
        assert_eq!(parse_command_answer("a\nexit x"), None);
        assert_eq!(parse_command_answer("a\nexit "), None);
        assert_eq!(parse_command_answer(""), None);
        assert_eq!(parse_command_answer("no exit line"), None);
    }
}
