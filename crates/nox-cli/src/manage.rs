//! `nox list|start|stop|restart`: status table and
//! start/stop/restart of VMs and image domains (microvm@… /
//! xen-image@…), filtered by state, store group and stale image; `--fresh`
//! for disposable VMs. A started VM gets its tray apps and session windows
//! again (vm-tray, vm-autostart). The domains come from the registry, the
//! state from systemd (nox_api::vm). main.rs parses the arguments (clap)
//! into a [`Sel`]; [`act_one`] is for callers inside nox (rollback, disp).

use std::collections::HashMap;
use std::ffi::OsString;
use std::path::Path;
use std::process::ExitCode;

use nox_api::vm::{ImageState, VmAction, VmActionResult, VmActions, VmList, VmState, VmStatus};
use nox_api::{Error, ErrorKind};

use crate::out::{self, err, Outcome};
use crate::registry::{self, Domain};
use crate::sys;

const STATE_DIR: &str = "/var/lib/microvms";

/// Which VMs a command applies to: names narrowed by the filters; filters
/// alone pick from all VMs
#[derive(Debug, Default, PartialEq, Clone)]
pub struct Sel {
    pub names: Vec<String>,
    /// Only running VMs
    pub running: bool,
    /// Only running VMs whose store image differs from the current one
    pub stale: bool,
    /// Only VMs of this store group (registry `storeGroup`)
    pub group: Option<String>,
}

/// Whether a running VM boots the current store image
fn image_state(vm: &str) -> ImageState {
    let dir = Path::new(STATE_DIR).join(vm);
    let booted = dir.join("booted");
    if !booted.exists() {
        return ImageState::None;
    }
    match store_image(&booted) {
        None => ImageState::None,
        Some(b) if Some(&b) == store_image(&dir.join("current")).as_ref() => ImageState::Ok,
        Some(_) => ImageState::Stale,
    }
}

/// Store image a runner boots from (none: e.g. a virtiofs store)
fn store_image(runner: &Path) -> Option<String> {
    if !runner.exists() {
        return None;
    }
    let closure = sys::output("nix-store", [OsString::from("-qR"), runner.into()])?;
    if let Some(l) = closure.lines().find(|l| l.contains("-microvm-store-disk.")) {
        return Some(l.to_string());
    }
    // Images outside the store (dom0/store-images.nix): only the xl.cfg names it
    let cfg = closure.lines().find(|l| l.ends_with("-xl.cfg"))?;
    image_in_xl_cfg(&std::fs::read_to_string(cfg).ok()?)
}

/// The store image file a runner's xl.cfg boots from (/var/lib/nox/images/…)
pub fn image_in_xl_cfg(text: &str) -> Option<String> {
    text.split(|c: char| c == '"' || c == ',' || c == '=' || c.is_whitespace())
        .find(|t| t.starts_with("/var/lib/nox/images/"))
        .map(str::to_string)
}

fn running_vms() -> Vec<String> {
    let out = sys::output(
        "systemctl",
        [
            "list-units",
            "--type=service",
            "--state=running",
            "--no-legend",
            "--no-pager",
            "microvm@*.service",
            "xen-image@*.service",
        ],
    )
    .unwrap_or_default();
    out.lines()
        .filter_map(|l| l.split_whitespace().next())
        .filter_map(|u| u.split_once('@'))
        .map(|(_, rest)| rest.trim_end_matches(".service").to_string())
        .collect()
}

/// Every named VM must be in the registry (full names only)
fn check_names(sel: &Sel, domains: &[Domain]) -> Result<(), Error> {
    match sel
        .names
        .iter()
        .find(|n| !domains.iter().any(|d| &d.name == *n))
    {
        Some(n) => Err(err(ErrorKind::NotFound, format!("Unknown VM: {n}"))),
        None => Ok(()),
    }
}

fn targets<'a>(sel: &Sel, domains: &'a [Domain]) -> Vec<&'a Domain> {
    let by_name = |n: &str| domains.iter().find(|d| d.name == n);
    let candidates: Vec<&Domain> = if !sel.names.is_empty() {
        sel.names
            .iter()
            .filter_map(|n| by_name(n))
            .filter(|d| !sel.running || sys::is_active(&d.service()))
            .collect()
    } else if sel.running {
        // A running unit the registry doesn't know is left out
        running_vms().iter().filter_map(|n| by_name(n)).collect()
    } else {
        domains.iter().collect()
    };
    candidates
        .into_iter()
        .filter(|d| sel.group.is_none() || d.store_group == sel.group)
        .filter(|d| !sel.stale || image_state(&d.name) == ImageState::Stale)
        .collect()
}

type UnitStates = HashMap<String, (String, String, String)>;

/// ActiveState, SubState, UnitFileState of the units, one systemctl call
fn unit_states(units: &[String]) -> UnitStates {
    let mut args = vec![
        "show".to_string(),
        "-p".into(),
        "Id,ActiveState,SubState,UnitFileState".into(),
    ];
    args.extend(units.iter().cloned());
    parse_show(&sys::output("systemctl", &args).unwrap_or_default())
}

fn parse_show(text: &str) -> UnitStates {
    let mut out = HashMap::new();
    for block in text.split("\n\n") {
        let mut f: HashMap<&str, &str> = HashMap::new();
        for line in block.lines() {
            if let Some((k, v)) = line.split_once('=') {
                f.insert(k, v);
            }
        }
        if let Some(id) = f.get("Id") {
            let get = |k| f.get(k).copied().unwrap_or("").to_string();
            out.insert(
                id.to_string(),
                (get("ActiveState"), get("SubState"), get("UnitFileState")),
            );
        }
    }
    out
}

fn or_dash(s: &str) -> &str {
    if s.is_empty() {
        "-"
    } else {
        s
    }
}

fn row(cols: [&str; 7]) -> String {
    format!(
        "{:<14} {:<10} {:<12} {:<10} {:<9} {:<6} {}",
        cols[0], cols[1], cols[2], cols[3], cols[4], cols[5], cols[6]
    )
    .trim_end()
    .to_string()
}

/// `nox rollback`: "gen <n>" / "mark" while the VM is rolled back, else "-"
/// (vm-rollback.nix: line 2 of /var/lib/microvms/<vm>/rollback.info)
pub fn rollback_label(vm: &str) -> Option<String> {
    let info = std::fs::read_to_string(Path::new(STATE_DIR).join(vm).join("rollback.info")).ok()?;
    let label = info.lines().nth(1)?.trim();
    Some(match label {
        "" => return None,
        "mark" => "mark".into(),
        n => format!("gen {n}"),
    })
}

/// One row of the table from systemd's fields (`states`: unit → active,
/// sub, enabled); `image` and `rollback` come from the state dir
fn status_row(
    d: &Domain,
    states: &UnitStates,
    image: ImageState,
    rollback: Option<String>,
) -> VmStatus {
    let empty = (String::new(), String::new(), String::new());
    let (active, sub, enabled) = states.get(&d.service()).unwrap_or(&empty);
    VmStatus {
        name: d.name.clone(),
        short: d.short.clone(),
        unit: d.unit.clone(),
        state: VmState::from_systemd(active),
        active: active.clone(),
        sub: sub.clone(),
        enabled: enabled.clone(),
        group: d.store_group.clone(),
        image,
        rollback,
        disposable: d.disposable,
        image_domain: d.image,
    }
}

fn status(targets: &[&Domain]) -> VmList {
    let units: Vec<String> = targets.iter().map(|d| d.service()).collect();
    let states = unit_states(&units);
    VmList {
        vms: targets
            .iter()
            .map(|d| status_row(d, &states, image_state(&d.name), rollback_label(&d.name)))
            .collect(),
    }
}

/// The IMAGE column
fn image_label(i: ImageState) -> &'static str {
    match i {
        ImageState::Ok => "ok",
        ImageState::Stale => "stale",
        ImageState::None => "-",
    }
}

/// The text of `nox list`: the table, or the empty-selection line
fn list_text(l: &VmList) -> Vec<String> {
    if l.vms.is_empty() {
        return vec!["No matching VMs found.".into()];
    }
    let mut lines = vec![
        row([
            "VM", "ACTIVE", "SUBSTATE", "ENABLED", "GROUP", "IMAGE", "ROLLBACK",
        ]),
        row([
            "--------------",
            "----------",
            "------------",
            "----------",
            "---------",
            "------",
            "--------",
        ]),
    ];
    for v in &l.vms {
        lines.push(row([
            &v.name,
            if v.active.is_empty() {
                "not-found"
            } else {
                &v.active
            },
            or_dash(&v.sub),
            or_dash(&v.enabled),
            v.group.as_deref().unwrap_or("-"),
            image_label(v.image),
            v.rollback.as_deref().unwrap_or("-"),
        ]));
    }
    lines
}

pub fn list_data(sel: &Sel) -> Result<VmList, Error> {
    let domains = registry::domains().map_err(|e| err(ErrorKind::Failed, format!("{e:#}")))?;
    check_names(sel, &domains)?;
    Ok(status(&targets(sel, &domains)))
}

/// `nox list` (and `nox` = `list --running`)
pub fn list(sel: &Sel) -> ExitCode {
    out::finish("list", list_data(sel).into(), |l| {
        for line in list_text(l) {
            println!("{line}");
        }
    })
}

/// --fresh: stop each (disposable) target and set its volume images aside;
/// the start then makes empty ones (the runner creates them)
fn fresh_images(sel: &Sel, targets: &[&Domain]) -> Result<(), Error> {
    if sel.names.is_empty() {
        return Err(err(ErrorKind::Usage, "--fresh needs VM names"));
    }
    if let Some(d) = targets.iter().find(|d| !d.disposable) {
        return Err(err(
            ErrorKind::Denied,
            format!("{} is not disposable (registry), --fresh refused", d.name),
        ));
    }
    for d in targets {
        let unit = d.service();
        out::say(&format!("sudo systemctl stop {unit}"));
        let rc = sys::run("sudo", ["systemctl", "stop", unit.as_str()]);
        if rc != 0 {
            return Err(err(
                ErrorKind::Failed,
                format!("systemctl stop {unit} failed ({rc})"),
            ));
        }
        // Image files are root's: sudo with password
        let dir = format!("{STATE_DIR}/{}", d.name);
        let rc = sys::run(
            "sudo",
            [
                "sh",
                "-c",
                r#"cd "$1" || exit 0; for f in *.img; do [ -e "$f" ] || continue; mv -f "$f" "$f.pre-fresh" && echo "set aside: $1/$f.pre-fresh"; done"#,
                "sh",
                dir.as_str(),
            ],
        );
        if rc != 0 {
            return Err(err(
                ErrorKind::Failed,
                format!("setting the images of {} aside failed ({rc})", d.name),
            ));
        }
    }
    Ok(())
}

/// A VM that was (re)started gets its tray apps (vm-tray) and its missing
/// windows from the session start (vm-autostart: terminal tab, zen, …);
/// nox backup uses it too after stopping a VM for the copy. The first
/// failing exit code, else 0
pub fn session_back(vm: &str) -> i32 {
    // vm-autostart only where vm-tray is, like before
    if !sys::on_path("vm-tray") {
        return 0;
    }
    for tool in ["vm-tray", "vm-autostart"] {
        if !sys::on_path(tool) {
            break;
        }
        let r = sys::run(tool, [vm]);
        if r != 0 {
            return r;
        }
    }
    0
}

fn verb(a: VmAction) -> &'static str {
    match a {
        VmAction::Start => "start",
        VmAction::Stop => "stop",
        VmAction::Restart => "restart",
    }
}

fn result(vm: &str, message: Option<String>) -> VmActionResult {
    VmActionResult {
        vm: vm.into(),
        ok: message.is_none(),
        message,
    }
}

/// One VM: the systemctl call, then its tray apps and session windows
/// for a (re)start. The flag: the session step failed, which ends a run
/// over several VMs (a failed systemctl call does not)
fn act_domain(action: VmAction, d: &Domain) -> (VmActionResult, bool) {
    let unit = d.service();
    let was_active = sys::is_active(&unit);
    let v = verb(action);
    out::say(&format!("systemctl {v} {unit}"));
    // No sudo: polkit lets the dom0 user manage the registry's VM units
    if sys::run("systemctl", [v, unit.as_str()]) != 0 {
        return (
            result(&d.name, Some(format!("systemctl {v} {unit} failed"))),
            false,
        );
    }
    let started = action == VmAction::Restart || (action == VmAction::Start && !was_active);
    if started {
        let r = session_back(&d.name);
        if r != 0 {
            let msg = format!("tray apps / session windows failed ({r})");
            return (result(&d.name, Some(msg)), true);
        }
    }
    (result(&d.name, None), false)
}

/// Start, stop or restart one VM (name or short alias) from inside nox
/// (nox rollback, nox disp): the same steps as `nox start|stop|restart`,
/// progress lines through `out::say`
pub fn act_one(action: VmAction, vm: &str) -> VmActionResult {
    let domains = match registry::domains() {
        Ok(d) => d,
        Err(e) => return result(vm, Some(format!("{e:#}"))),
    };
    match registry::find(&domains, vm) {
        Some(d) => act_domain(action, d).0,
        None => result(vm, Some(format!("Unknown VM: {vm}"))),
    }
}

fn act_data(action: VmAction, sel: &Sel, fresh: bool) -> Outcome<VmActions> {
    let domains = match registry::domains() {
        Ok(d) => d,
        Err(e) => return Outcome::fail(ErrorKind::Failed, format!("{e:#}")),
    };
    if let Err(e) = check_names(sel, &domains) {
        return Outcome::from(Err(e));
    }
    let targets = targets(sel, &domains);
    let mut actions = VmActions {
        action,
        fresh,
        results: Vec::new(),
    };
    if targets.is_empty() {
        return Outcome::ok(actions);
    }
    if fresh {
        if action == VmAction::Stop {
            return Outcome::fail(ErrorKind::Usage, "--fresh only with start or restart");
        }
        if let Err(e) = fresh_images(sel, &targets) {
            return Outcome::from(Err(e));
        }
    }
    for d in &targets {
        let (r, fatal) = act_domain(action, d);
        actions.results.push(r);
        if fatal {
            break;
        }
    }
    match failed_message(&actions.results, targets.len()) {
        Some(msg) => Outcome::partial(actions, ErrorKind::Failed, msg),
        None => Outcome::ok(actions),
    }
}

/// "<n> of <m> failed" when a VM failed (`total`: the VMs asked for)
fn failed_message(results: &[VmActionResult], total: usize) -> Option<String> {
    let n = results.iter().filter(|r| !r.ok).count();
    (n > 0).then(|| format!("{n} of {total} failed"))
}

/// `nox start|stop|restart [--fresh]` over the selected VMs
pub fn act(action: VmAction, sel: &Sel, fresh: bool) -> ExitCode {
    out::finish(verb(action), act_data(action, sel, fresh), |a| {
        if a.results.is_empty() {
            println!("No matching VMs found.");
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn image_from_xl_cfg() {
        let cfg = "disk = [ \"format=raw, vdev=xvda, access=ro, target=/var/lib/nox/images/desktop/abc-microvm-store-disk.erofs\", \"format=raw, vdev=xvdb, access=rw, target=/var/lib/microvms/chat/home.img\" ]\n";
        assert_eq!(
            image_in_xl_cfg(cfg).as_deref(),
            Some("/var/lib/nox/images/desktop/abc-microvm-store-disk.erofs")
        );
        assert_eq!(image_in_xl_cfg("disk = [ ]\n"), None);
    }

    #[test]
    fn filters_without_systemd() {
        let doms = registry::sample();
        assert_eq!(targets(&Sel::default(), &doms).len(), 5);
        let group = Sel {
            group: Some("desktop".into()),
            ..Sel::default()
        };
        let t = targets(&group, &doms);
        assert_eq!(t.len(), 1);
        assert_eq!(t[0].name, "chat");
        let named = Sel {
            names: vec!["disp".into(), "builder".into()],
            ..Sel::default()
        };
        let t: Vec<&str> = targets(&named, &doms)
            .iter()
            .map(|d| d.name.as_str())
            .collect();
        assert_eq!(t, ["disp", "builder"]);
        // a name and a group that do not match
        let none = Sel {
            names: vec!["disp".into()],
            group: Some("desktop".into()),
            ..Sel::default()
        };
        assert!(targets(&none, &doms).is_empty());
    }

    #[test]
    fn unknown_names() {
        let doms = registry::sample();
        let ok = Sel {
            names: vec!["chat".into()],
            ..Sel::default()
        };
        assert!(check_names(&ok, &doms).is_ok());
        // full names only, like the script
        let bad = Sel {
            names: vec!["chat".into(), "c".into()],
            ..Sel::default()
        };
        let e = check_names(&bad, &doms).unwrap_err();
        assert_eq!(e.kind, ErrorKind::NotFound);
        assert_eq!(e.message, "Unknown VM: c");
    }

    #[test]
    fn systemctl_show_blocks() {
        let s = parse_show(
            "Id=microvm@chat.service\nActiveState=active\nSubState=running\nUnitFileState=enabled\n\n\
             Id=xen-image@x.service\nActiveState=inactive\nSubState=dead\nUnitFileState=\n",
        );
        assert_eq!(
            s["microvm@chat.service"],
            ("active".into(), "running".into(), "enabled".into())
        );
        assert_eq!(s["xen-image@x.service"].2, "");
        assert_eq!(or_dash(&s["xen-image@x.service"].2), "-");
    }

    fn sample_list() -> VmList {
        let doms = registry::sample();
        let states = parse_show(
            "Id=microvm@chat.service\nActiveState=active\nSubState=running\nUnitFileState=enabled\n\n\
             Id=microvm@disp.service\nActiveState=inactive\nSubState=dead\nUnitFileState=\n",
        );
        VmList {
            vms: vec![
                status_row(&doms[0], &states, ImageState::Stale, Some("gen 12".into())),
                status_row(&doms[2], &states, ImageState::None, None),
                // a registry VM without a unit on this machine
                status_row(&doms[1], &states, ImageState::None, None),
            ],
        }
    }

    #[test]
    fn state_mapping_in_rows() {
        let l = sample_list();
        assert_eq!(l.vms[0].state, VmState::Running);
        assert_eq!(l.vms[1].state, VmState::Stopped);
        assert!(l.vms[1].disposable);
        assert_eq!(l.vms[2].state, VmState::Unknown);
        assert_eq!(l.vms[2].active, "");
    }

    #[test]
    fn list_json_shape() {
        let v = serde_json::to_value(sample_list()).unwrap();
        let chat = &v["vms"][0];
        assert_eq!(chat["name"], "chat");
        assert_eq!(chat["short"], "c");
        assert_eq!(chat["unit"], "microvm@chat");
        assert_eq!(chat["state"], "running");
        assert_eq!(chat["group"], "desktop");
        assert_eq!(chat["image"], "stale");
        assert_eq!(chat["rollback"], "gen 12");
        assert_eq!(chat["imageDomain"], false);
        assert_eq!(v["vms"][1]["rollback"], serde_json::Value::Null);
        assert_eq!(v["vms"][2]["state"], "unknown");
    }

    #[test]
    fn list_text_is_the_old_table() {
        let t = list_text(&sample_list());
        assert_eq!(
            t[0],
            "VM             ACTIVE     SUBSTATE     ENABLED    GROUP     IMAGE  ROLLBACK"
        );
        assert_eq!(
            t[1],
            "-------------- ---------- ------------ ---------- --------- ------ --------"
        );
        assert_eq!(
            t[2],
            "chat           active     running      enabled    desktop   stale  gen 12"
        );
        assert_eq!(
            t[3],
            "disp           inactive   dead         -          -         -      -"
        );
        assert_eq!(
            t[4],
            "builder        not-found  -            -          -         -      -"
        );
        assert_eq!(
            list_text(&VmList::default()),
            ["No matching VMs found.".to_string()]
        );
    }

    #[test]
    fn action_json_shape_and_failures() {
        let results = vec![
            result("chat", None),
            result(
                "irc",
                Some("systemctl restart microvm@irc.service failed".into()),
            ),
        ];
        assert_eq!(
            failed_message(&results, 3).as_deref(),
            Some("1 of 3 failed")
        );
        assert_eq!(failed_message(&results[..1], 1), None);
        let v = serde_json::to_value(VmActions {
            action: VmAction::Restart,
            fresh: false,
            results,
        })
        .unwrap();
        assert_eq!(v["action"], "restart");
        assert_eq!(v["fresh"], false);
        assert_eq!(
            v["results"][0],
            serde_json::json!({"vm": "chat", "ok": true, "message": null})
        );
        assert_eq!(v["results"][1]["ok"], false);
        assert!(v["results"][1]["message"].is_string());
    }

    #[test]
    fn verbs() {
        assert_eq!(verb(VmAction::Start), "start");
        assert_eq!(verb(VmAction::Stop), "stop");
        assert_eq!(verb(VmAction::Restart), "restart");
    }

    #[test]
    fn fresh_refusals() {
        let doms = registry::sample();
        let all: Vec<&Domain> = doms.iter().collect();
        let e = fresh_images(&Sel::default(), &all).unwrap_err();
        assert_eq!(e.kind, ErrorKind::Usage);
        let named = Sel {
            names: vec!["chat".into()],
            ..Sel::default()
        };
        let e = fresh_images(&named, &[&doms[0]]).unwrap_err();
        assert_eq!(e.kind, ErrorKind::Denied);
        assert_eq!(
            e.message,
            "chat is not disposable (registry), --fresh refused"
        );
    }
}
