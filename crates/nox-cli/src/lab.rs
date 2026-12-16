//! `nox lab list|attach|detach`: labTarget VMs on sys-firewall's lab bridge
//! `vm-lab` while kali tests its apps (port of the script vm-lab). The
//! targets are the registry section `lab` (NoX nixos/modules/xen-lab.nix);
//! the bridge itself is driven with `sudo xl`. The vif is not persistent.

use std::process::{Command, ExitCode, Stdio};

use nox_api::lab::{LabChange, LabChangeKind, LabList, LabState, LabTarget};
use nox_api::{Error, ErrorKind};
use serde::Deserialize;

use crate::out::{self, err, Outcome};
use crate::{registry, sys};

/// One `lab` registry entry
#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
struct Entry {
    name: String,
    short: String,
    mac: String,
    address: String,
}

/// The registry's lab targets; none = this machine has no lab bridge
fn targets() -> Result<Vec<Entry>, Error> {
    let t: Vec<Entry> =
        registry::section("lab").map_err(|e| err(ErrorKind::Failed, format!("{e:#}")))?;
    if t.is_empty() {
        return Err(err(
            ErrorKind::Missing,
            "this machine has no lab bridge (NoX services.xen-lab, with kali)",
        ));
    }
    Ok(t)
}

/// A target by name or short name
fn lookup<'a>(targets: &'a [Entry], key: &str) -> Result<&'a Entry, Error> {
    targets
        .iter()
        .find(|t| t.name == key || t.short == key)
        .ok_or_else(|| {
            err(
                ErrorKind::Denied,
                format!("{key} is no lab target (registry labTarget)"),
            )
        })
}

/// The vif with `mac` is in the output of `xl network-list` (case-insensitive,
/// the MAC as a word between spaces)
fn mac_listed(network_list: &str, mac: &str) -> bool {
    network_list
        .to_lowercase()
        .contains(&format!(" {} ", mac.to_lowercase()))
}

/// The Xen domain of a registry VM
fn domain(name: &str) -> String {
    format!("{name}-vm")
}

/// `sudo -n xl domid <name>-vm` succeeds: the domain runs (NOPASSWD rule,
/// dom0/tools/privileges.nix)
fn running(name: &str) -> bool {
    Command::new("sudo")
        .args(["-n", "xl", "domid", &domain(name)])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success())
}

/// The target's vif is on the bridge; an error when xl cannot tell (no
/// sudo rule, xl failed): that is not "detached"
fn attached(t: &Entry) -> Result<bool, Error> {
    let dom = domain(&t.name);
    let o = Command::new("sudo")
        .args(["-n", "xl", "network-list", dom.as_str()])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .map_err(|e| err(ErrorKind::Failed, format!("cannot run sudo: {e}")))?;
    if !o.status.success() {
        return Err(err(
            ErrorKind::Failed,
            format!("sudo -n xl network-list {dom} failed ({})", o.status),
        ));
    }
    Ok(mac_listed(&String::from_utf8_lossy(&o.stdout), &t.mac))
}

fn state_of(t: &Entry) -> LabState {
    if !running(&t.name) {
        LabState::NotRunning
    } else {
        match attached(t) {
            Ok(true) => LabState::Attached,
            Ok(false) => LabState::Detached,
            Err(_) => LabState::Unknown,
        }
    }
}

fn state_text(s: LabState) -> &'static str {
    match s {
        LabState::NotRunning => "not running",
        LabState::Attached => "attached",
        LabState::Detached => "detached",
        LabState::Unknown => "unknown (xl network-list failed)",
    }
}

/// One row of the `nox lab list` table
fn table_row(t: &LabTarget) -> String {
    format!(
        "{:<10} {:<4} {:<12} {}",
        t.name,
        t.short,
        t.address,
        state_text(t.state)
    )
}

pub fn list() -> ExitCode {
    let r = targets().map(|ts| LabList {
        targets: ts
            .iter()
            .map(|t| LabTarget {
                name: t.name.clone(),
                short: t.short.clone(),
                address: t.address.clone(),
                state: state_of(t),
            })
            .collect(),
    });
    let o = match r {
        Ok(l) => {
            let unknown: Vec<&str> = l
                .targets
                .iter()
                .filter(|t| t.state == LabState::Unknown)
                .map(|t| t.name.as_str())
                .collect();
            if unknown.is_empty() {
                Outcome::ok(l)
            } else {
                let msg = format!("cannot read the vifs of {}", unknown.join(", "));
                Outcome::partial(l, ErrorKind::Failed, msg)
            }
        }
        Err(e) => Err(e).into(),
    };
    out::finish("lab list", o, |l| {
        for t in &l.targets {
            println!("{}", table_row(t));
        }
    })
}

/// The running target to change: lookup, VM running
fn prepare(vm: &str) -> Result<Entry, Error> {
    let ts = targets()?;
    let t = lookup(&ts, vm)?.clone();
    if !running(&t.name) {
        return Err(err(
            ErrorKind::Conflict,
            format!("{} is not running", t.name),
        ));
    }
    Ok(t)
}

fn attach_inner(vm: &str) -> Result<LabChange, Error> {
    let t = prepare(vm)?;
    if !running("sys-firewall") {
        return Err(err(ErrorKind::Conflict, "sys-firewall is not running"));
    }
    let change = |kind| LabChange {
        vm: t.name.clone(),
        address: t.address.clone(),
        change: kind,
    };
    if attached(&t)? {
        return Ok(change(LabChangeKind::AlreadyAttached));
    }
    let mac = format!("mac={}", t.mac);
    let rc = sys::run(
        "sudo",
        [
            "-n",
            "xl",
            "network-attach",
            domain(&t.name).as_str(),
            mac.as_str(),
            "bridge=vm-lab",
            "backend=sys-firewall-vm",
        ],
    );
    if rc != 0 {
        return Err(err(
            ErrorKind::Failed,
            format!("xl network-attach failed ({rc})"),
        ));
    }
    Ok(change(LabChangeKind::Attached))
}

fn detach_inner(vm: &str) -> Result<LabChange, Error> {
    let t = prepare(vm)?;
    let change = |kind| LabChange {
        vm: t.name.clone(),
        address: t.address.clone(),
        change: kind,
    };
    if !attached(&t)? {
        return Ok(change(LabChangeKind::NotAttached));
    }
    let rc = sys::run(
        "sudo",
        [
            "-n",
            "xl",
            "network-detach",
            domain(&t.name).as_str(),
            t.mac.as_str(),
        ],
    );
    if rc != 0 {
        return Err(err(
            ErrorKind::Failed,
            format!("xl network-detach failed ({rc})"),
        ));
    }
    Ok(change(LabChangeKind::Detached))
}

/// The line the script printed for a change
fn change_text(c: &LabChange) -> String {
    match c.change {
        LabChangeKind::Attached => {
            format!(
                "nox lab: {} attached, reachable from kali at {}",
                c.vm, c.address
            )
        }
        LabChangeKind::AlreadyAttached => {
            format!(
                "nox lab: {} is already on the lab bridge ({})",
                c.vm, c.address
            )
        }
        LabChangeKind::Detached => format!("nox lab: {} detached", c.vm),
        LabChangeKind::NotAttached => format!("nox lab: {} is not on the lab bridge", c.vm),
    }
}

pub fn attach(vm: &str) -> ExitCode {
    let o: Outcome<LabChange> = attach_inner(vm).into();
    out::finish("lab attach", o, |c| println!("{}", change_text(c)))
}

pub fn detach(vm: &str) -> ExitCode {
    let o: Outcome<LabChange> = detach_inner(vm).into();
    out::finish("lab detach", o, |c| println!("{}", change_text(c)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Vec<Entry> {
        serde_json::from_str(
            r#"[{"name":"coding","short":"cd","mac":"00:16:3e:aa:00:0a","address":"10.5.0.10"},
                {"name":"chat","short":"chat","mac":"00:16:3E:AA:00:0B","address":"10.5.0.11"}]"#,
        )
        .unwrap()
    }

    #[test]
    fn lookup_by_name_or_short() {
        let t = sample();
        assert_eq!(lookup(&t, "coding").unwrap().address, "10.5.0.10");
        assert_eq!(lookup(&t, "cd").unwrap().name, "coding");
        let e = lookup(&t, "kali").unwrap_err();
        assert_eq!(e.kind, ErrorKind::Denied);
        assert_eq!(e.message, "kali is no lab target (registry labTarget)");
    }

    #[test]
    fn network_list_match() {
        let out = "Idx BE Mac Addr.         handle state evt-ch   tx-/rx-ring-ref BE-path\n\
                   0   0  00:16:3E:AA:00:0A     0     4      -1    768/769         /local/domain/1/backend/vif/3/0\n";
        assert!(mac_listed(out, "00:16:3e:aa:00:0a"));
        assert!(mac_listed(out, "00:16:3E:AA:00:0A"));
        assert!(!mac_listed(out, "00:16:3e:aa:00:0b"));
        // A MAC at the very end of the output has no space after it
        assert!(!mac_listed("x 00:16:3e:aa:00:0a", "00:16:3e:aa:00:0a"));
        assert!(!mac_listed("", "00:16:3e:aa:00:0a"));
    }

    #[test]
    fn table_and_texts() {
        let row = |state| {
            table_row(&LabTarget {
                name: "coding".into(),
                short: "cd".into(),
                address: "10.5.0.10".into(),
                state,
            })
        };
        assert_eq!(
            row(LabState::Attached),
            "coding     cd   10.5.0.10    attached"
        );
        assert!(row(LabState::NotRunning).ends_with("10.5.0.10    not running"));
        assert!(row(LabState::Detached).ends_with("detached"));
        let c = |change| LabChange {
            vm: "coding".into(),
            address: "10.5.0.10".into(),
            change,
        };
        assert_eq!(
            change_text(&c(LabChangeKind::Attached)),
            "nox lab: coding attached, reachable from kali at 10.5.0.10"
        );
        assert_eq!(
            change_text(&c(LabChangeKind::AlreadyAttached)),
            "nox lab: coding is already on the lab bridge (10.5.0.10)"
        );
        assert_eq!(
            change_text(&c(LabChangeKind::Detached)),
            "nox lab: coding detached"
        );
        assert_eq!(
            change_text(&c(LabChangeKind::NotAttached)),
            "nox lab: coding is not on the lab bridge"
        );
        assert_eq!(domain("coding"), "coding-vm");
    }

    #[test]
    fn entries_parse() {
        let e: Vec<Entry> =
            serde_json::from_str(r#"[{"name":"a","short":"a","mac":"m","address":"10.5.0.1"}]"#)
                .unwrap();
        assert_eq!(e[0].mac, "m");
    }
}
