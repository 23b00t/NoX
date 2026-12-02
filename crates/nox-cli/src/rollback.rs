//! `nox rollback <vm> …` and `nox gc` (port of vm-rollback and vm-gc): a
//! MicroVM's runner from an older system generation (or its mark) as its
//! `current`, and deleting old system generations. State per VM in
//! /var/lib/microvms/<vm> (root's, hence sudo): `rollback` (GC root of the
//! runner it is rolled back to), `rollback.info` (line 1 the system it was
//! made under, line 2 the label: generation number or `mark`), `mark` (one
//! known-good runner, GC root). NoX nixos/dom0/tools/vm-rollback.nix has the
//! activation side (sync on switch, restore on boot). The runner of a
//! generation is read from the install unit of that system.

use std::fs;
use std::io::Write;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};

use nox_api::rollback::{
    EntryKind, GcReport, RollbackChange, RollbackChangeKind, RollbackEntry, RollbackList,
};
use nox_api::vm::VmAction;
use nox_api::{Error, ErrorKind};

use crate::out::{self, err, Outcome};
use crate::{manage, registry, sys};

const STATE: &str = "/var/lib/microvms";
const PROFILES: &str = "/nix/var/nix/profiles";
const STORE: &str = "/nix/store/";

/// What `nox rollback <vm> …` asks for
pub enum Op {
    /// The generations (and the mark) with a runner for the VM
    List,
    /// `--gen <n|mark>`
    Gen(String),
    Mark,
    Unmark,
    Reset,
}

// ---- pure parts ----

/// The ExecStart program (first word) of an install unit
fn exec_start(unit: &str) -> Option<String> {
    unit.lines().find_map(|l| {
        let rest = l.strip_prefix("ExecStart=")?;
        let exe = rest.split(' ').next()?;
        Some(exe.to_string())
    })
}

/// The runner an install script links as `current`: the line
/// `ln -sTf /nix/store/… current`
fn current_link(script: &str) -> Option<String> {
    script.lines().find_map(|l| {
        let target = l.strip_prefix("ln -sTf ")?.strip_suffix(" current")?;
        (target.starts_with(STORE) && !target.contains(' ')).then(|| target.to_string())
    })
}

/// The generation numbers of `system-<n>-link` names, ascending
fn parse_generations<S: AsRef<str>>(names: &[S]) -> Vec<u32> {
    let mut gens: Vec<u32> = names
        .iter()
        .filter_map(|n| {
            n.as_ref()
                .strip_prefix("system-")?
                .strip_suffix("-link")?
                .parse()
                .ok()
        })
        .collect();
    gens.sort_unstable();
    gens
}

/// The generations `nox gc` deletes: all but the newest `keep`
fn old_generations(gens: &[u32], keep: u32) -> Vec<u32> {
    let keep = keep as usize;
    gens[..gens.len().saturating_sub(keep)].to_vec()
}

/// Content of `rollback.info`
fn info_content(system: &str, label: &str) -> String {
    format!("{system}\n{label}\n")
}

/// The info file's label (line 2)
fn info_label(info: &str) -> Option<&str> {
    info.lines().nth(1)
}

/// A system generation as the listing sees it
struct GenInfo {
    n: u32,
    time: u64,
    /// Its runner for the VM (None: no such VM in that system)
    runner: Option<String>,
    /// It is the running system
    running: bool,
}

/// The rows of `nox rollback <vm>`: generations with a runner, the running
/// system if no generation is it, the mark
fn build_entries(
    gens: &[GenInfo],
    sys: &str,
    cur: &str,
    mark: Option<&str>,
    unlisted_time: u64,
    mark_time: u64,
) -> Vec<RollbackEntry> {
    let mut out = Vec::new();
    let mut found = false;
    for g in gens {
        found |= g.running;
        let Some(r) = g.runner.as_deref().filter(|r| !r.is_empty()) else {
            continue;
        };
        out.push(RollbackEntry {
            kind: EntryKind::Generation,
            generation: Some(g.n),
            time: g.time,
            runner: r.to_string(),
            running_system: r == sys,
            current: r == cur,
            mark: Some(r) == mark,
        });
    }
    if !found {
        out.push(RollbackEntry {
            kind: EntryKind::Unlisted,
            generation: None,
            time: unlisted_time,
            runner: sys.to_string(),
            running_system: true,
            current: sys == cur,
            mark: Some(sys) == mark,
        });
    }
    if let Some(m) = mark {
        out.push(RollbackEntry {
            kind: EntryKind::Mark,
            generation: None,
            time: mark_time,
            runner: m.to_string(),
            running_system: false,
            current: m == cur,
            mark: false,
        });
    }
    out
}

/// ` (running system) (current) (mark)` as the script printed it
fn marks_text(e: &RollbackEntry) -> String {
    let mut m = String::new();
    if e.running_system {
        m += " (running system)";
    }
    if e.current {
        m += " (current)";
    }
    if e.mark {
        m += " (mark)";
    }
    m
}

fn short_runner(r: &str) -> &str {
    r.strip_prefix(STORE).unwrap_or(r)
}

const HEADER: &str = "GEN    DATE                 RUNNER";

/// One listing row; `date` is the formatted time
fn row_text(e: &RollbackEntry, date: &str) -> String {
    let gen = match (e.kind, e.generation) {
        (EntryKind::Generation, Some(n)) => n.to_string(),
        (EntryKind::Mark, _) => "mark".to_string(),
        _ => "-".to_string(),
    };
    format!(
        "{:<6} {:<20} {}{}",
        gen,
        date,
        short_runner(&e.runner),
        marks_text(e)
    )
}

// ---- system access ----

fn fail(msg: impl Into<String>) -> Error {
    err(ErrorKind::Failed, msg)
}

/// `date -d @<t> '+%F %R'` (local time)
fn date_text(t: u64) -> String {
    let arg = format!("@{t}");
    sys::output("date", ["-d", arg.as_str(), "+%F %R"])
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| t.to_string())
}

/// Modification time of a link itself (`stat -c %Y`)
fn link_time(p: &Path) -> u64 {
    fs::symlink_metadata(p)
        .map(|m| m.mtime().max(0) as u64)
        .unwrap_or(0)
}

/// The runner the install unit of `system` links as the VM's `current`
fn runner_of(system: &str, vm: &str) -> Option<String> {
    let unit = fs::read_to_string(format!(
        "{system}/etc/systemd/system/install-microvm-{vm}.service"
    ))
    .ok()?;
    let script = fs::read_to_string(exec_start(&unit)?).ok()?;
    current_link(&script)
}

fn readlink(p: &Path) -> Option<String> {
    fs::read_link(p)
        .ok()
        .map(|t| t.to_string_lossy().into_owned())
}

fn canon(p: &str) -> Option<String> {
    fs::canonicalize(p)
        .ok()
        .map(|t| t.to_string_lossy().into_owned())
}

/// The system generations, ascending
fn generations() -> Vec<u32> {
    let names: Vec<String> = fs::read_dir(PROFILES)
        .map(|d| {
            d.filter_map(|e| e.ok())
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    parse_generations(&names)
}

fn gen_link(n: impl std::fmt::Display) -> String {
    format!("{PROFILES}/system-{n}-link")
}

/// `sudo prog args…` with stdout dropped and `stdin` (if any) written to it
fn sudo(args: &[&str], stdin: Option<&str>) -> Result<(), Error> {
    let mut cmd = Command::new("sudo");
    cmd.args(args).stdout(Stdio::null());
    if stdin.is_some() {
        cmd.stdin(Stdio::piped());
    }
    let cmdline = args.join(" ");
    let mut child = cmd
        .spawn()
        .map_err(|e| fail(format!("cannot run sudo {cmdline}: {e}")))?;
    if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
        let _ = pipe.write_all(text.as_bytes());
    }
    match child.wait() {
        Ok(s) if s.success() => Ok(()),
        _ => Err(fail(format!("sudo {cmdline} failed"))),
    }
}

/// Restarts the VM the way `nox restart <vm>` does. The one place that
/// calls into manage.rs; true if it succeeded
fn restart(vm: &str) -> bool {
    out::say(&format!("restarting {vm}"));
    manage::act_one(VmAction::Restart, vm).ok
}

/// The MicroVM `vm` (registry domains with a microvm@ unit)
fn check_microvm(vm: &str) -> Result<(), Error> {
    let domains = registry::domains().map_err(|e| fail(format!("{e:#}")))?;
    if domains
        .iter()
        .any(|d| d.name == vm && d.unit.starts_with("microvm@"))
    {
        Ok(())
    } else {
        Err(err(
            ErrorKind::NotFound,
            format!("{vm}: not a MicroVM (image domains have no runner to roll back)"),
        ))
    }
}

/// What the operations share: the VM's state dir and runners
struct Vm {
    name: String,
    dir: String,
    /// What it starts from
    cur: String,
    /// The running system's runner
    sys: String,
    mark: Option<String>,
}

fn load(vm: &str) -> Result<Vm, Error> {
    let dir = format!("{STATE}/{vm}");
    let cur = readlink(&Path::new(&dir).join("current"))
        .ok_or_else(|| fail(format!("{dir}/current: not a link")))?;
    let sys = runner_of("/run/current-system", vm)
        .filter(|r| !r.is_empty())
        .ok_or_else(|| fail(format!("the running system has no runner for {vm}")))?;
    let mark = readlink(&Path::new(&dir).join("mark"));
    Ok(Vm {
        name: vm.into(),
        dir,
        cur,
        sys,
        mark,
    })
}

fn list(v: &Vm) -> RollbackList {
    let running = canon("/run/current-system");
    let gens: Vec<GenInfo> = generations()
        .into_iter()
        .map(|n| {
            let link = gen_link(n);
            GenInfo {
                n,
                time: link_time(Path::new(&link)),
                runner: runner_of(&link, &v.name),
                running: canon(&link).is_some() && canon(&link) == running,
            }
        })
        .collect();
    RollbackList {
        vm: v.name.clone(),
        entries: build_entries(
            &gens,
            &v.sys,
            &v.cur,
            v.mark.as_deref(),
            link_time(Path::new("/run/current-system")),
            link_time(&Path::new(&v.dir).join("mark")),
        ),
    }
}

fn change(v: &Vm, kind: RollbackChangeKind) -> RollbackChange {
    RollbackChange {
        vm: v.name.clone(),
        change: kind,
        generation: None,
        runner: None,
        restarted: false,
    }
}

fn set_gen(v: &Vm, label: &str) -> Outcome<RollbackChange> {
    let r = if label == "mark" {
        match &v.mark {
            Some(m) => m.clone(),
            None => {
                return Outcome::fail(
                    ErrorKind::NotFound,
                    format!("{} has no mark (nox rollback {} --mark)", v.name, v.name),
                )
            }
        }
    } else {
        let link = gen_link(label);
        if !Path::new(&link).exists() {
            return Outcome::fail(ErrorKind::NotFound, format!("no generation {label}"));
        }
        match runner_of(&link, &v.name).filter(|r| !r.is_empty()) {
            Some(r) => r,
            None => {
                return Outcome::fail(
                    ErrorKind::NotFound,
                    format!("generation {label} has no {}", v.name),
                )
            }
        }
    };
    if r == v.sys {
        return Outcome::fail(
            ErrorKind::Conflict,
            format!(
                "{}: generation {label} has the running system's runner, use --reset",
                v.name
            ),
        );
    }
    let info = info_content(&canon("/run/current-system").unwrap_or_default(), label);
    let steps = || -> Result<(), Error> {
        // $state/<vm> belongs to the microvm user: the links need root.
        // rollback: GC root, the generation can be deleted (nox gc) while
        // the rollback holds
        let root = format!("{}/rollback", v.dir);
        sudo(&["nix-store", "--realise", &r, "--add-root", &root], None)?;
        let info_file = format!("{}/rollback.info", v.dir);
        sudo(&["tee", &info_file], Some(&info))?;
        sudo(&["ln", "-sTf", &r, &format!("{}/current", v.dir)], None)
    };
    if let Err(e) = steps() {
        return Outcome::fail(e.kind, e.message);
    }
    let what = if label == "mark" {
        "mark".to_string()
    } else {
        format!("generation {label}")
    };
    out::say(&format!(
        "{}: current = {what} (until another system is activated or --reset)",
        v.name
    ));
    let mut c = change(v, RollbackChangeKind::RolledBack);
    c.generation = Some(label.to_string());
    c.runner = Some(r);
    c.restarted = restart(&v.name);
    finish_restart(c)
}

/// The change, with the restart's failure as the error
fn finish_restart(c: RollbackChange) -> Outcome<RollbackChange> {
    if c.restarted {
        Outcome::ok(c)
    } else {
        let msg = format!("restart of {} failed", c.vm);
        Outcome::partial(c, ErrorKind::Failed, msg)
    }
}

fn mark(v: &Vm) -> Outcome<RollbackChange> {
    let root = format!("{}/mark", v.dir);
    if let Err(e) = sudo(
        &["nix-store", "--realise", &v.cur, "--add-root", &root],
        None,
    ) {
        return Outcome::fail(e.kind, e.message);
    }
    out::say(&format!(
        "{}: mark = {} (back to it with: nox rollback {} --gen mark)",
        v.name,
        short_runner(&v.cur),
        v.name
    ));
    let mut c = change(v, RollbackChangeKind::Marked);
    c.runner = Some(v.cur.clone());
    Outcome::ok(c)
}

fn unmark(v: &Vm) -> Outcome<RollbackChange> {
    if v.mark.is_none() {
        out::say(&format!("{} has no mark", v.name));
        return Outcome::ok(change(v, RollbackChangeKind::NoMark));
    }
    // Only the link (the GC root): a rollback to the mark keeps its own
    // root (`rollback`) and holds until --reset or the next system
    if let Err(e) = sudo(&["rm", "-f", &format!("{}/mark", v.dir)], None) {
        return Outcome::fail(e.kind, e.message);
    }
    out::say(&format!("{}: mark dropped", v.name));
    let info = fs::read_to_string(format!("{}/rollback.info", v.dir)).ok();
    if info.as_deref().and_then(info_label) == Some("mark") {
        out::say(&format!(
            "{} still runs from the former mark (back with: nox rollback {} --reset)",
            v.name, v.name
        ));
    }
    let mut c = change(v, RollbackChangeKind::Unmarked);
    c.runner = v.mark.clone();
    Outcome::ok(c)
}

fn reset(v: &Vm) -> Outcome<RollbackChange> {
    let steps = || -> Result<(), Error> {
        sudo(&["ln", "-sTf", &v.sys, &format!("{}/current", v.dir)], None)?;
        sudo(
            &[
                "rm",
                "-f",
                &format!("{}/rollback", v.dir),
                &format!("{}/rollback.info", v.dir),
            ],
            None,
        )
    };
    if let Err(e) = steps() {
        return Outcome::fail(e.kind, e.message);
    }
    out::say(&format!("{}: current = running system", v.name));
    let mut c = change(v, RollbackChangeKind::Reset);
    c.runner = Some(v.sys.clone());
    c.restarted = restart(&v.name);
    finish_restart(c)
}

pub fn main(vm: &str, op: Op) -> ExitCode {
    let state = check_microvm(vm).and_then(|()| load(vm));
    let v = match state {
        Ok(v) => v,
        Err(e) => {
            return out::finish_quiet::<RollbackChange>(
                "rollback",
                Outcome::fail(e.kind, e.message),
            );
        }
    };
    match op {
        Op::List => out::finish("rollback", Outcome::ok(list(&v)), |l| {
            println!("{HEADER}");
            for e in &l.entries {
                println!("{}", row_text(e, &date_text(e.time)));
            }
        }),
        Op::Gen(label) => out::finish_quiet("rollback", set_gen(&v, &label)),
        Op::Mark => out::finish_quiet("rollback", mark(&v)),
        Op::Unmark => out::finish_quiet("rollback", unmark(&v)),
        Op::Reset => out::finish_quiet("rollback", reset(&v)),
    }
}

// ---- gc ----

fn gc_inner(keep: u32, dry_run: bool) -> Result<GcReport, Error> {
    if keep < 1 {
        return Err(err(ErrorKind::Usage, "--keep: a number >= 1"));
    }
    let gens = generations();
    let old = old_generations(&gens, keep);
    let running = canon("/run/current-system");
    let nums = |g: &[u32]| g.iter().map(u32::to_string).collect::<Vec<_>>().join(" ");
    out::say(&format!("generations: {}", nums(&gens)));
    if old.is_empty() {
        out::say(&format!("nothing to delete (keeping {keep})"));
    } else {
        out::say(&format!("deleting: {}", nums(&old)));
    }
    for g in &old {
        if canon(&gen_link(g)).is_some() && canon(&gen_link(g)) == running {
            return Err(err(
                ErrorKind::Conflict,
                format!("generation {g} is the running system: kept"),
            ));
        }
    }
    let report = GcReport {
        generations: gens,
        deleted: old.clone(),
        keep,
        dry_run,
    };
    let drop: Vec<String> = old.iter().map(u32::to_string).collect();
    if dry_run {
        // Store images outside the store (dom0/store-images.nix) the
        // deletion would free
        if sys::on_path("nox-image") {
            let args = ["gc", "-n", "--drop"]
                .into_iter()
                .map(String::from)
                .chain(drop);
            if sys::run("nox-image", args) != 0 {
                return Err(fail("nox-image gc -n failed"));
            }
        }
        return Ok(report);
    }
    let step = |rc: i32, what: &str| {
        if rc == 0 {
            Ok(())
        } else {
            Err(fail(format!("{what} failed")))
        }
    };
    if !old.is_empty() {
        let profile = format!("{PROFILES}/system");
        let args = ["nix-env", "-p", &profile, "--delete-generations"]
            .into_iter()
            .map(String::from)
            .chain(drop);
        step(sys::run("sudo", args), "nix-env --delete-generations")?;
        // Boot menu without the deleted generations; the default entry stays
        // the profile's newest generation
        let switch = format!(
            "{}/bin/switch-to-configuration",
            canon(&profile).unwrap_or(profile)
        );
        step(
            sys::run("sudo", [switch.as_str(), "boot"]),
            "switch-to-configuration boot",
        )?;
    }
    step(sys::run("sudo", ["nix-store", "--gc"]), "nix-store --gc")?;
    // Store images no remaining generation, rollback or mark boots from
    if sys::on_path("nox-image") {
        step(sys::run("sudo", ["nox-image", "gc"]), "nox-image gc")?;
    }
    Ok(report)
}

pub fn gc(keep: u32, dry_run: bool) -> ExitCode {
    out::finish_quiet("gc", gc_inner(keep, dry_run).into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unit_and_script_parsing() {
        let unit = "[Unit]\nDescription=x\n[Service]\nExecStart=/nix/store/aaa-install/bin/install-microvm-chat --flag\nType=oneshot\n";
        assert_eq!(
            exec_start(unit).as_deref(),
            Some("/nix/store/aaa-install/bin/install-microvm-chat")
        );
        assert_eq!(exec_start("[Service]\nType=oneshot\n"), None);
        let script = "#!/bin/sh\nmkdir -p x\nln -sTf /nix/store/bbb-microvm-chat current\nln -sTf /nix/store/ccc other\n";
        assert_eq!(
            current_link(script).as_deref(),
            Some("/nix/store/bbb-microvm-chat")
        );
        // Not under /nix/store, other link name, trailing text
        assert_eq!(current_link("ln -sTf /tmp/x current\n"), None);
        assert_eq!(current_link("ln -sTf /nix/store/x booted\n"), None);
        assert_eq!(current_link("ln -sTf /nix/store/x y current\n"), None);
        assert_eq!(current_link("echo ln -sTf /nix/store/x current\n"), None);
    }

    #[test]
    fn generation_sorting_and_selection() {
        let names = [
            "system-10-link",
            "system-2-link",
            "system",
            "system-1-link",
            "foo-3-link",
            "system-x-link",
        ];
        assert_eq!(parse_generations(&names), vec![1, 2, 10]);
        let gens = [1, 2, 3, 4, 5];
        assert_eq!(old_generations(&gens, 3), vec![1, 2]);
        assert_eq!(old_generations(&gens, 5), Vec::<u32>::new());
        // keep larger than the count: nothing, no underflow
        assert_eq!(old_generations(&gens, 99), Vec::<u32>::new());
        assert_eq!(old_generations(&[], 3), Vec::<u32>::new());
        assert_eq!(old_generations(&gens, 1), vec![1, 2, 3, 4]);
    }

    #[test]
    fn info_file() {
        assert_eq!(info_content("/nix/store/sys", "7"), "/nix/store/sys\n7\n");
        assert_eq!(info_label("/nix/store/sys\nmark\n"), Some("mark"));
        assert_eq!(info_label("/nix/store/sys\n"), None);
    }

    fn g(n: u32, runner: Option<&str>, running: bool) -> GenInfo {
        GenInfo {
            n,
            time: u64::from(n) * 100,
            runner: runner.map(|r| {
                if r.is_empty() {
                    String::new()
                } else {
                    format!("/nix/store/{r}")
                }
            }),
            running,
        }
    }

    #[test]
    fn listing_marks() {
        let gens = [
            g(1, Some("r1"), false),
            g(2, None, false),
            g(3, Some(""), false),
            g(4, Some("r4"), false),
            g(5, Some("r5"), true),
        ];
        let e = build_entries(
            &gens,
            "/nix/store/r5",
            "/nix/store/r4",
            Some("/nix/store/r1"),
            9,
            50,
        );
        let rows: Vec<String> = e.iter().map(|e| row_text(e, "D")).collect();
        assert_eq!(
            rows,
            [
                "1      D                    r1 (mark)",
                "4      D                    r4 (current)",
                "5      D                    r5 (running system)",
                "mark   D                    r1",
            ]
        );
        assert_eq!(e[0].generation, Some(1));
        assert_eq!(e[3].kind, EntryKind::Mark);
        assert_eq!(e[3].time, 50);
    }

    #[test]
    fn listing_unlisted_running_system() {
        // No generation is the running system
        let gens = [g(1, Some("r1"), false)];
        let e = build_entries(
            &gens,
            "/nix/store/rs",
            "/nix/store/rs",
            Some("/nix/store/rs"),
            9,
            50,
        );
        assert_eq!(e.len(), 3);
        assert_eq!(e[1].kind, EntryKind::Unlisted);
        assert_eq!(e[1].time, 9);
        assert_eq!(
            row_text(&e[1], "D"),
            "-      D                    rs (running system) (current) (mark)"
        );
        // The mark row is only `current`, never running system or mark
        assert_eq!(
            row_text(&e[2], "D"),
            "mark   D                    rs (current)"
        );
        // A running generation without the VM still counts as found
        let none = [g(1, None, true)];
        assert!(build_entries(&none, "/nix/store/rs", "/nix/store/x", None, 0, 0).is_empty());
        assert_eq!(HEADER, format!("{:<6} {:<20} {}", "GEN", "DATE", "RUNNER"));
    }

    #[test]
    fn gc_keep_zero_is_usage() {
        let e = gc_inner(0, true).unwrap_err();
        assert_eq!(e.kind, ErrorKind::Usage);
        assert_eq!(e.message, "--keep: a number >= 1");
    }
}
