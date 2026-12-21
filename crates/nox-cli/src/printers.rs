//! `nox printers [--menu]`: find the IPP printers in the local network.
//! sys-net names its networks (rpc `lan`), sys-print scans them on TCP 631
//! and asks each hit for name and model (rpc `printers`, vms/sys-print).
//! In a terminal: a table; `--menu` (desktop entry "Find printers"): rofi,
//! the chosen printer's address goes into vm-clip's store (paste with
//! Mod+Alt+V into a VM) and dom0's clipboard. Starts sys-print when it is
//! not running; it keeps running for printing. Port of nox-printers; the
//! domain comes from the registry `domains`.

use std::fs::{DirBuilder, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};
use std::time::Duration;

use nox_api::printers::{Printer, Printers};
use nox_api::{Error, ErrorKind};

use crate::out::{self, err, Outcome};
use crate::{registry, rpc, sys};

const VM: &str = "sys-print";
const NET_VM: &str = "sys-net";
const HEADER: [&str; 3] = ["ADDRESS", "NAME", "MODEL"];

/// The printers of an `ok` answer: its rows `address<TAB>name<TAB>model`
/// after the first line; control characters dropped (the VM is untrusted).
/// Rows whose address is not an IP address, or whose name or model is
/// longer than MAX_TEXT characters, are dropped: the address ends up in
/// the clipboard
fn parse_rows(answer: &str) -> Vec<Printer> {
    answer
        .lines()
        .skip(1)
        .filter(|l| !l.is_empty())
        .map(|l| {
            let mut f = l.splitn(3, '\t').map(out::untrusted_line);
            Printer {
                address: f.next().unwrap_or_default(),
                name: f.next().unwrap_or_default(),
                model: f.next().unwrap_or_default(),
            }
        })
        .filter(|p| {
            valid_address(&p.address)
                && p.name.chars().count() <= MAX_TEXT
                && p.model.chars().count() <= MAX_TEXT
        })
        .collect()
}

const MAX_TEXT: usize = 128;

/// A literal IPv4/IPv6 address, nothing else
fn valid_address(a: &str) -> bool {
    a.parse::<std::net::IpAddr>().is_ok()
}

/// `column -t -s $'\t' -N ADDRESS,NAME,MODEL`: columns padded to their
/// widest cell plus two spaces, the last one not padded
fn table(printers: &[Printer]) -> String {
    let rows: Vec<[&str; 3]> = std::iter::once(HEADER)
        .chain(printers.iter().map(|p| [&*p.address, &*p.name, &*p.model]))
        .collect();
    let width = |i: usize| rows.iter().map(|r| r[i].chars().count()).max().unwrap_or(0);
    let (w0, w1) = (width(0), width(1));
    let mut s = String::new();
    for r in rows {
        let pad =
            |cell: &str, w: usize| format!("{cell}{}  ", " ".repeat(w - cell.chars().count()));
        s.push_str(&format!("{}{}{}\n", pad(r[0], w0), pad(r[1], w1), r[2]));
    }
    s
}

/// The networks as `tr '\n' ' '` shows them in the messages
fn nets_text(nets: &[String]) -> String {
    nets.iter().map(|n| format!("{n} ")).collect()
}

/// rofi's lines: `name – model – address`
fn menu_lines(printers: &[Printer]) -> String {
    printers
        .iter()
        .map(|p| format!("{} – {} – {}\n", p.name, p.model, p.address))
        .collect()
}

/// The address of the chosen line (after the last ` – `)
fn picked_address(pick: &str) -> &str {
    pick.rsplit_once(" – ").map_or(pick, |(_, ip)| ip)
}

fn notify(menu: bool, msg: &str) {
    if menu {
        sys::notify("Printers", msg);
    }
}

/// The answer of a service without a trailing newline (`$(…)`)
fn answer(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes)
        .trim_end_matches('\n')
        .to_string()
}

/// sys-print up, relay connected, ping answered; the scanned networks
fn scan(menu: bool) -> Result<Printers, Error> {
    let domains = registry::domains().map_err(|e| err(ErrorKind::Failed, format!("{e:#}")))?;
    let d = registry::find(&domains, VM)
        .ok_or_else(|| err(ErrorKind::Missing, "this machine has no sys-print"))?;
    let service = d.service();
    if !sys::is_active(&service) {
        notify(menu, "starting sys-print …");
        eprintln!("starting sys-print …");
        let started = Command::new("systemctl")
            .args(["start", &service])
            .stdout(out::child_stdout())
            .status();
        if !started.is_ok_and(|s| s.success()) {
            return Err(err(ErrorKind::Failed, "sys-print does not start"));
        }
    }
    // Its relay connects after the boot (marker as in nox disp); 2 minutes
    // at most
    let ready = PathBuf::from(format!("/run/nox-relay/{VM}.ready"));
    if !ready.exists() {
        eprintln!("waiting for sys-print's relay …");
        for _ in 0..240 {
            if ready.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(500));
        }
        if !ready.exists() {
            return Err(err(
                ErrorKind::Unavailable,
                format!(
                    "sys-print's relay did not connect within 2 minutes (journalctl -u {} -u nox-relay-sys-print)",
                    d.unit
                ),
            ));
        }
    }
    let pong = rpc::call("ping", VM, b"", 10).map(|o| answer(&o));
    if pong.as_deref() != Some("ok") {
        let what = pong
            .filter(|p| !p.is_empty())
            .unwrap_or_else(|| "timeout".into());
        return Err(err(
            ErrorKind::Unavailable,
            format!(
                "sys-print does not answer ping: {} (journalctl -u nox-relay-sys-print)",
                out::untrusted_line(&what)
            ),
        ));
    }

    let lan = rpc::call("lan", NET_VM, b"", 20)
        .ok_or_else(|| err(ErrorKind::Unavailable, "sys-net names no network"))?;
    let nets: Vec<String> = answer(&lan).lines().map(out::untrusted_line).collect();
    if nets.iter().all(String::is_empty) {
        return Err(err(
            ErrorKind::NotFound,
            "sys-net has no local network (no Wi-Fi/LAN?)",
        ));
    }
    notify(menu, &format!("Scanning {}…", nets_text(&nets)));
    eprintln!("scanning {}…", nets_text(&nets));
    let input = format!("{}\n", nets.join("\n"));
    let reply = rpc::call("printers", VM, input.as_bytes(), 120)
        .map(|o| answer(&o))
        .ok_or_else(|| err(ErrorKind::Failed, "scan in sys-print failed"))?;
    if !reply.starts_with("ok") {
        return Err(err(
            ErrorKind::Failed,
            format!("sys-print: {}", out::untrusted_line(&reply)),
        ));
    }
    let printers = parse_rows(&reply);
    if printers.is_empty() {
        return Err(err(
            ErrorKind::NotFound,
            format!("No printer found (TCP 631) in {}", nets_text(&nets)),
        ));
    }
    Ok(Printers {
        networks: nets,
        printers,
    })
}

/// rofi: the chosen line; None if nothing was chosen
fn choose(printers: &[Printer]) -> Result<Option<String>, Error> {
    let mut rofi = Command::new("rofi")
        .args(["-dmenu", "-i", "-no-custom", "-p", "Printer"])
        .args(["-theme", "/etc/xdg/rofi/config.rasi"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| err(ErrorKind::Missing, format!("cannot run rofi: {e}")))?;
    let mut stdin = rofi.stdin.take().expect("piped");
    let _ = crate::sys::write_child(&mut stdin, menu_lines(printers).as_bytes());
    drop(stdin);
    let o = rofi
        .wait_with_output()
        .map_err(|e| err(ErrorKind::Failed, format!("rofi: {e}")))?;
    Ok(o.status.success().then(|| answer(&o.stdout)))
}

/// vm-clip's store (Mod+Alt+V pastes it into the focused VM) and dom0's
/// clipboard
fn publish(ip: &str) -> Result<(), Error> {
    if !valid_address(ip) {
        return Err(err(ErrorKind::Failed, "not an IP address: not copied"));
    }
    let runtime = std::env::var_os("XDG_RUNTIME_DIR")
        .filter(|v| !v.is_empty())
        .ok_or_else(|| err(ErrorKind::Failed, "XDG_RUNTIME_DIR is not set"))?;
    let store = PathBuf::from(runtime).join("vm-clip");
    let failed = |what: &str, e: std::io::Error| err(ErrorKind::Failed, format!("{what}: {e}"));
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&store)
        .map_err(|e| failed("cannot create the clipboard store", e))?;
    for (file, content) in [("data", ip), ("source", "dom0\n")] {
        OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(store.join(file))
            .and_then(|mut f| f.write_all(content.as_bytes()))
            .map_err(|e| failed("cannot write the clipboard store", e))?;
    }
    let mut wl = Command::new("wl-copy")
        .args(["--type", "text/plain"])
        .stdin(Stdio::piped())
        .spawn()
        .map_err(|e| err(ErrorKind::Missing, format!("cannot run wl-copy: {e}")))?;
    let _ = crate::sys::write_child(&mut wl.stdin.take().expect("piped"), ip.as_bytes());
    if !wl.wait().is_ok_and(|s| s.success()) {
        return Err(err(ErrorKind::Failed, "wl-copy failed"));
    }
    Ok(())
}

fn menu_action(p: &Printers) -> Result<(), Error> {
    let Some(pick) = choose(&p.printers)? else {
        return Ok(());
    };
    let ip = picked_address(&pick);
    publish(ip)?;
    sys::notify(
        "Printers",
        &format!("{ip} copied, paste with Mod+Alt+V (VM) or Ctrl+V (dom0)"),
    );
    Ok(())
}

pub fn main(menu: bool) -> ExitCode {
    let mut o: Outcome<Printers> = scan(menu).into();
    if menu {
        if let Some(p) = &o.data {
            if let Err(e) = menu_action(p) {
                o = Outcome::fail(e.kind, e.message);
            }
        }
        if let Some(e) = &o.error {
            sys::notify("Printers", &e.message);
        }
    }
    out::finish("printers", o, |p| {
        if !menu {
            print!("{}", table(&p.printers));
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(a: &str, n: &str, m: &str) -> Printer {
        Printer {
            address: a.into(),
            name: n.into(),
            model: m.into(),
        }
    }

    #[test]
    fn rows() {
        let got = parse_rows(
            "ok\n192.168.1.5\tOffice\tHP LaserJet\n\n10.0.0.2\tA\x1b[2J\t\n10.0.0.3\tonly name\n",
        );
        assert_eq!(
            got,
            [
                p("192.168.1.5", "Office", "HP LaserJet"),
                p("10.0.0.2", "A?[2J", ""),
                p("10.0.0.3", "only name", ""),
            ]
        );
        assert!(parse_rows("ok\n").is_empty());
        assert!(parse_rows("ok").is_empty());
        // tabs in the model stay in it
        assert_eq!(parse_rows("ok\n1.2.3.4\tb\tc\td")[0].model, "c?d");
    }

    #[test]
    fn odd_rows_are_dropped() {
        let long = "x".repeat(MAX_TEXT + 1);
        let got = parse_rows(&format!(
            "ok\n1.2.3.4; curl x\tA\tB\n$(id)\tA\tB\nprinter.lan\tA\tB\n\tA\tB\n10.0.0.1\t{long}\tB\n10.0.0.2\tA\t{long}\nfe80::1\tv6\tM\n10.0.0.3\tok\tM\n"
        ));
        assert_eq!(got, [p("fe80::1", "v6", "M"), p("10.0.0.3", "ok", "M")]);
    }

    #[test]
    fn column_layout() {
        let t = table(&[
            p("192.168.1.5", "Office", "HP LaserJet"),
            p("10.0.0.2", "Lab printer", "Brother"),
            p("10.0.0.3", "x", ""),
        ]);
        assert_eq!(
            t,
            "ADDRESS      NAME         MODEL\n\
             192.168.1.5  Office       HP LaserJet\n\
             10.0.0.2     Lab printer  Brother\n\
             10.0.0.3     x            \n"
        );
        assert_eq!(table(&[]), "ADDRESS  NAME  MODEL\n");
    }

    #[test]
    fn menu_text() {
        let ps = [p("10.0.0.2", "Lab", "Brother HL")];
        assert_eq!(menu_lines(&ps), "Lab – Brother HL – 10.0.0.2\n");
        assert_eq!(picked_address("Lab – Brother HL – 10.0.0.2"), "10.0.0.2");
        assert_eq!(picked_address("10.0.0.2"), "10.0.0.2");
        assert_eq!(nets_text(&["a".into(), "b".into()]), "a b ");
    }

    #[test]
    fn answers() {
        assert_eq!(answer(b"ok\n\n"), "ok");
        assert_eq!(answer(b""), "");
    }
}
