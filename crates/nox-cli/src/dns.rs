//! `nox dns [native|default]`: where sys-net's resolver forwards the
//! queries of the VMs (through sys-firewall) and dom0. `native` switches to
//! the DNS servers the network hands out by DHCP (a captive portal's login
//! with nox.dns.doh or nox.dns.servers set) until sys-net restarts,
//! `default` back to nox.dns (rpc `dns`, vms/sys-net).

use std::process::ExitCode;

use nox_api::dns::{Dns, DnsMode};
use nox_api::{Error, ErrorKind};

use crate::out::{self, err};
use crate::rpc;

const NET_VM: &str = "sys-net";

#[derive(Clone, Copy)]
pub enum Action {
    Status,
    Native,
    Default,
}

impl Action {
    fn word(self) -> &'static str {
        match self {
            Action::Status => "status",
            Action::Native => "native",
            Action::Default => "default",
        }
    }
}

fn mode(word: &str) -> Option<DnsMode> {
    match word {
        "dhcp" => Some(DnsMode::Dhcp),
        "servers" => Some(DnsMode::Servers),
        "doh" => Some(DnsMode::Doh),
        "native" => Some(DnsMode::Native),
        _ => None,
    }
}

/// The state sys-net's nox-dns-ctl prints: `configured <mode>`, `mode
/// <mode>`, `server <address>`…, `doh <n>` (untrusted: unknown or missing
/// fields make it no answer)
fn parse(body: &str) -> Option<Dns> {
    let (mut configured, mut current, mut doh) = (None, None, None);
    let mut servers = Vec::new();
    for line in body.lines() {
        match line.split_once(' ') {
            Some(("configured", m)) => configured = mode(m),
            Some(("mode", m)) => current = mode(m),
            Some(("server", s)) => servers.push(out::untrusted_line(s)),
            Some(("doh", n)) => doh = Some(n.parse().ok()?),
            _ => return None,
        }
    }
    let configured = configured.filter(|m| *m != DnsMode::Native)?;
    Some(Dns {
        configured,
        mode: current?,
        servers,
        doh,
    })
}

fn mode_text(m: DnsMode) -> &'static str {
    match m {
        DnsMode::Dhcp => "the network's DNS (DHCP)",
        DnsMode::Servers => "nox.dns.servers",
        DnsMode::Doh => "DoH (nox.dns.doh)",
        DnsMode::Native => "the network's DNS (nox dns native, until sys-net restarts)",
    }
}

fn text(d: &Dns) -> String {
    let mut s = format!("mode: {}\n", mode_text(d.mode));
    if d.mode != d.configured {
        s.push_str(&format!(
            "configured: {} (nox dns default)\n",
            mode_text(d.configured)
        ));
    }
    match (d.mode, d.doh) {
        (DnsMode::Doh, Some(n)) => s.push_str(&format!("servers: {n} DoH server(s)\n")),
        _ if d.servers.is_empty() => {
            s.push_str("servers: none (the network hands out none: not connected yet?)\n")
        }
        _ => s.push_str(&format!("servers: {}\n", d.servers.join(" "))),
    }
    s
}

fn run(action: Action) -> Result<Dns, Error> {
    let (body, rc) = rpc::command(NET_VM, "dns", action.word()).ok_or_else(|| {
        err(
            ErrorKind::Unavailable,
            "sys-net does not answer (rpc dns; journalctl -u nox-relay-sys-net)",
        )
    })?;
    if rc != 0 {
        let why = body
            .lines()
            .last()
            .map(out::untrusted_line)
            .unwrap_or_default();
        return Err(err(
            ErrorKind::Failed,
            format!("sys-net: {why} (exit {rc})"),
        ));
    }
    parse(&body).ok_or_else(|| {
        err(
            ErrorKind::Failed,
            "sys-net's answer is not a DNS state (older sys-net? nox restart sys-net after the update)",
        )
    })
}

pub fn main(action: Action) -> ExitCode {
    let command = match action {
        Action::Status => "dns",
        Action::Native => "dns native",
        Action::Default => "dns default",
    };
    out::finish(command, run(action).into(), |d| {
        if matches!(action, Action::Native) && d.configured == DnsMode::Dhcp {
            println!("nox.dns is not set: the network's DNS is what runs anyway");
        }
        print!("{}", text(d));
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_the_state() {
        let d = parse("configured doh\nmode native\nserver 172.18.0.1\n").unwrap();
        assert_eq!(d.configured, DnsMode::Doh);
        assert_eq!(d.mode, DnsMode::Native);
        assert_eq!(d.servers, vec!["172.18.0.1"]);
        assert_eq!(d.doh, None);
        let d = parse("configured doh\nmode doh\ndoh 2").unwrap();
        assert_eq!(d.doh, Some(2));
        assert!(d.servers.is_empty());
    }

    #[test]
    fn refuses_odd_answers() {
        assert!(parse("mode dhcp").is_none());
        assert!(parse("configured native\nmode native").is_none());
        assert!(parse("configured dhcp\nmode cloud").is_none());
        assert!(parse("configured dhcp\nmode dhcp\nhello").is_none());
        assert!(parse("configured doh\nmode doh\ndoh x").is_none());
    }

    #[test]
    fn text_names_the_override() {
        let d = Dns {
            configured: DnsMode::Doh,
            mode: DnsMode::Native,
            servers: vec!["172.18.0.1".into()],
            doh: None,
        };
        let t = text(&d);
        assert!(t.contains("nox dns native"));
        assert!(t.contains("configured: DoH"));
        assert!(t.contains("172.18.0.1"));
    }
}
