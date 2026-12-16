//! `nox usb …`, `nox input to|back`: USB devices of sys-usb for the VMs
//! (Qubes model, USB/IP). Port of the scripts vm-usb, input-to, input-back.
//!
//! Sources: sys-usb's `usb` rpc service (`list`, `bind`, `unbind`, `allow`,
//! `deny`, `allowed`, `inputs`, `bt-export`), the VMs' `usbip` service
//! (`attach`, `detach`, `bt-import`), the registry section `usb` (targets,
//! device policy, input lists; NoX modules/xen-usb.nix) and the state in
//! `/run/vm-usb` (`VM_USB_STATE` overrides it):
//! - `assign`: `busid vendor:product vm invocation` per line (vm `-`: taken
//!   back by hand, stays in sys-usb until unplugged),
//! - `input-allowed`: `busid vendor:product` (input devices let into dom0),
//! - `lock`: flock, held per command and per round of `auto`.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};
use std::time::Duration;

use nox_api::usb::{
    InputChange, InputChangeKind, InputResult, UsbChange, UsbChangeKind, UsbDevice, UsbList, UsbVia,
};
use nox_api::{Error, ErrorKind};
use serde::Deserialize;

use crate::out::{self, err, Outcome};
use crate::{registry, rpc, sys};

const STATE_DIR: &str = "/run/vm-usb";

/// A VM that takes USB devices (registry `usb.targets`)
#[derive(Deserialize, Debug, Clone, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Target {
    name: String,
    #[serde(default)]
    short: Option<String>,
    /// Address on the USB/IP link (usbipd's allow list)
    link: String,
}

/// A device of the registry inventory (registry `usb.devices`)
#[derive(Deserialize, Debug, Clone, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Policy {
    /// vendor:product
    id: String,
    name: String,
    /// A VM, `host` (dom0's input whitelist), `sys-usb` or none
    #[serde(default)]
    default_owner: Option<String>,
    /// Empty: any target VM; `-`: nobody
    #[serde(default)]
    allowed_owners: Vec<String>,
}

/// Devices `nox input to <vm>` hands over
#[derive(Deserialize, Debug, Clone, Default, PartialEq)]
struct InputVm {
    /// host-allow devices (registry names)
    #[serde(default)]
    devices: Vec<String>,
    /// vm-reserved Bluetooth adapters (with --bt)
    #[serde(default)]
    bluetooth: Vec<String>,
}

/// registry section `usb`
#[derive(Deserialize, Debug, Clone, Default, PartialEq)]
struct Registry {
    #[serde(default)]
    targets: Vec<Target>,
    #[serde(default)]
    devices: Vec<Policy>,
    #[serde(default)]
    input: BTreeMap<String, InputVm>,
    /// Names `nox input back` takes away from VMs
    #[serde(default)]
    back: Vec<String>,
}

impl Registry {
    /// The VM by name, short alias or `<name>-vm`
    fn resolve_vm(&self, v: &str) -> Option<&Target> {
        self.targets
            .iter()
            .find(|t| t.name == v || t.short.as_deref() == Some(v) || format!("{}-vm", t.name) == v)
    }

    fn link(&self, vm: &str) -> Option<&str> {
        self.targets
            .iter()
            .find(|t| t.name == vm)
            .map(|t| t.link.as_str())
    }

    fn policy(&self, vp: &str) -> Option<&Policy> {
        self.devices.iter().find(|p| p.id == vp)
    }

    /// Registry devices only to their allowedOwners, unknown ones to any target
    fn may_attach(&self, vp: &str, vm: &str) -> bool {
        match self.policy(vp) {
            Some(p) => p.allowed_owners.is_empty() || p.allowed_owners.iter().any(|o| o == vm),
            None => true,
        }
    }

    /// defaultOwner of a registry device (`host` and `sys-usb` included)
    fn default_owner(&self, vp: &str) -> Option<&str> {
        self.policy(vp).and_then(|p| p.default_owner.as_deref())
    }
}

/// One line of sys-usb's `list`: `busid vendor:product status bt name`
#[derive(Debug, Clone, PartialEq)]
struct Dev {
    busid: String,
    vp: String,
    /// `2` = in use by a VM, a digit otherwise, `-` unknown
    status: String,
    bt: bool,
    name: String,
}

/// One line of the assign file
#[derive(Debug, Clone, PartialEq)]
struct Assign {
    busid: String,
    vp: String,
    /// `-`: detached by hand
    vm: String,
    /// systemd InvocationID of the VM's unit when it was attached
    inv: String,
}

impl Assign {
    fn line(&self) -> String {
        format!("{} {} {} {}", self.busid, self.vp, self.vm, self.inv)
    }
}

// ---- pure parts -----------------------------------------------------------

/// `^[0-9]+-[0-9]+(\.[0-9]+)*$`
fn is_busid(s: &str) -> bool {
    let digits = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit());
    match s.split_once('-') {
        Some((bus, rest)) => digits(bus) && rest.split('.').all(digits),
        None => false,
    }
}

/// `^[0-9a-f]{4}:[0-9a-f]{4}$`
fn is_vp(s: &str) -> bool {
    let hex4 = |p: &str| p.len() == 4 && p.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    s.split_once(':').is_some_and(|(v, p)| hex4(v) && hex4(p))
}

/// sys-usb's device list, checked strictly (busids end up in commands for the
/// VMs): 5 fields, other lines are dropped
fn parse_list(text: &str) -> Vec<Dev> {
    text.lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            let [busid, vp, status, bt, name] = f[..] else {
                return None;
            };
            let status_ok = status == "-" || status.bytes().all(|b| b.is_ascii_digit());
            let name_ok = name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._?-".contains(&b));
            (is_busid(busid) && is_vp(vp) && status_ok && (bt == "0" || bt == "1") && name_ok).then(
                || Dev {
                    busid: busid.into(),
                    vp: vp.into(),
                    status: status.into(),
                    bt: bt == "1",
                    name: name.into(),
                },
            )
        })
        .collect()
}

fn parse_assign(text: &str) -> Vec<Assign> {
    text.lines()
        .filter_map(|l| {
            let mut f = l.split_whitespace();
            let busid = f.next()?;
            Some(Assign {
                busid: busid.into(),
                vp: f.next().unwrap_or("").into(),
                vm: f.next().unwrap_or("").into(),
                inv: f.next().unwrap_or("").into(),
            })
        })
        .collect()
}

fn render_assign(a: &[Assign]) -> String {
    a.iter().map(|x| x.line() + "\n").collect()
}

/// Lines of input-allowed without the ones of `busid`
fn drop_input(inputs: &mut Vec<String>, busid: &str) {
    inputs.retain(|l| l.split_whitespace().next() != Some(busid));
}

/// `set_line`: the busid's lines replaced by `new` (None: dropped)
fn set_assign(assign: &mut Vec<Assign>, busid: &str, new: Option<Assign>) {
    assign.retain(|a| a.busid != busid);
    assign.extend(new);
}

/// The VM a busid is assigned to (`-` included)
fn assigned_vm<'a>(assign: &'a [Assign], busid: &str) -> Option<&'a str> {
    assign
        .iter()
        .find(|a| a.busid == busid)
        .map(|a| a.vm.as_str())
}

/// Device by busid, vendor:product or registry name; exactly one match
fn resolve_dev<'a>(devs: &'a [Dev], policy: &[Policy], d: &str) -> Option<&'a Dev> {
    let key = policy
        .iter()
        .find(|p| p.name == d)
        .map_or(d, |p| p.id.as_str());
    let mut m = devs.iter().filter(|x| x.busid == key || x.vp == key);
    match (m.next(), m.next()) {
        (Some(x), None) => Some(x),
        _ => None,
    }
}

/// The devices as `nox usb list` shows them: owner from the assign file,
/// else the allow-input list, else the input whitelist, else sys-usb
fn build_devices(
    devs: &[Dev],
    assign: &[Assign],
    inputs: &[String],
    reg: &Registry,
) -> Vec<UsbDevice> {
    devs.iter()
        .map(|d| {
            let policy = reg.policy(&d.vp);
            let assigned = assign
                .iter()
                .find(|a| a.busid == d.busid && a.vp == d.vp && a.vm != "-")
                .map(|a| a.vm.clone());
            let (owner, via) = if let Some(vm) = assigned {
                (vm, Some(UsbVia::Assignment))
            } else if inputs.contains(&format!("{} {}", d.busid, d.vp)) {
                ("dom0".into(), Some(UsbVia::AllowInput))
            } else if reg.default_owner(&d.vp) == Some("host") {
                ("dom0".into(), Some(UsbVia::InputWhitelist))
            } else {
                ("sys-usb".into(), None)
            };
            UsbDevice {
                busid: d.busid.clone(),
                id: d.vp.clone(),
                name: policy.map_or_else(|| d.name.clone(), |p| p.name.clone()),
                registered: policy.is_some(),
                bluetooth: d.bt,
                owner,
                via,
            }
        })
        .collect()
}

/// The owner column of the list
fn owner_text(d: &UsbDevice) -> String {
    match d.via {
        Some(UsbVia::AllowInput) => "dom0 (allow-input)".into(),
        Some(UsbVia::InputWhitelist) => "dom0 (input whitelist)".into(),
        _ => d.owner.clone(),
    }
}

/// `nox usb list` as the script printed it (` [bt]` only on unregistered names)
pub fn render_list(devices: &[UsbDevice]) -> String {
    let row = |a: &str, b: &str, c: &str, d: &str| format!("{a:<8} {b:<10} {c:<28} {d}\n");
    let mut s = row("BUSID", "ID", "NAME", "OWNER");
    for d in devices {
        let name = if d.bluetooth && !d.registered {
            format!("{} [bt]", d.name)
        } else {
            d.name.clone()
        };
        s += &row(&d.busid, &d.id, &name, &owner_text(d));
    }
    s
}

/// What a round does about the assignments
#[derive(Debug, PartialEq)]
enum Step {
    /// Device gone; detach it in the VM if that runs (`detach_from`)
    Unplugged {
        busid: String,
        vp: String,
        detach_from: Option<String>,
    },
    /// The VM stopped or restarted: the device goes back to sys-usb
    Restarted {
        busid: String,
        vp: String,
        vm: String,
    },
}

/// First pass of a round: the assignments that stay and what to do about the
/// others. `running(vm)` is the VM's invocation id, empty if it is not running
fn prune_assign(
    assign: &[Assign],
    devs: &[Dev],
    running: &dyn Fn(&str) -> String,
) -> (Vec<Assign>, Vec<Step>) {
    let (mut keep, mut steps) = (Vec::new(), Vec::new());
    for a in assign {
        let plugged = devs.iter().any(|d| d.busid == a.busid && d.vp == a.vp);
        if !plugged {
            let detach_from = (a.vm != "-" && !running(&a.vm).is_empty()).then(|| a.vm.clone());
            steps.push(Step::Unplugged {
                busid: a.busid.clone(),
                vp: a.vp.clone(),
                detach_from,
            });
        } else if a.vm != "-" && running(&a.vm) != a.inv {
            steps.push(Step::Restarted {
                busid: a.busid.clone(),
                vp: a.vp.clone(),
                vm: a.vm.clone(),
            });
        } else {
            keep.push(a.clone());
        }
    }
    (keep, steps)
}

/// Assignments whose device is not in use (status != 2) after sys-usb or the
/// link came back, with the device's bt flag
fn to_reattach(assign: &[Assign], devs: &[Dev]) -> Vec<(Assign, bool)> {
    assign
        .iter()
        .filter(|a| a.vm != "-")
        .filter_map(|a| {
            let d = devs.iter().find(|d| d.busid == a.busid)?;
            (d.status != "2").then(|| (a.clone(), d.bt))
        })
        .collect()
}

/// Input lines whose device is still plugged in
fn keep_inputs(inputs: &[String], devs: &[Dev]) -> Vec<String> {
    inputs
        .iter()
        .filter(|l| {
            let mut f = l.split_whitespace();
            matches!((f.next(), f.next()), (Some(b), Some(vp))
                if devs.iter().any(|d| d.busid == b && d.vp == vp))
        })
        .cloned()
        .collect()
}

/// Link addresses usbipd should accept: the VMs with an assignment
fn want_ips(assign: &[Assign], reg: &Registry) -> Vec<String> {
    let vms: BTreeSet<&str> = assign
        .iter()
        .filter(|a| a.vm != "-")
        .map(|a| a.vm.as_str())
        .collect();
    vms.into_iter()
        .filter_map(|vm| reg.link(vm))
        .filter(|ip| !ip.is_empty())
        .map(String::from)
        .collect()
}

/// (to allow, to deny) for usbipd's list
fn allowed_diff(want: &[String], have: &[String]) -> (Vec<String>, Vec<String>) {
    let allow = want.iter().filter(|w| !have.contains(w)).cloned().collect();
    let deny = have.iter().filter(|h| !want.contains(h)).cloned().collect();
    (allow, deny)
}

/// Of the devices of `nox input to` (+ the Bluetooth ones with --bt): the ones
/// that are plugged in, and the ones that are not
fn select_input<'a>(
    wanted: &'a [String],
    present: &[UsbDevice],
) -> (Vec<&'a String>, Vec<&'a String>) {
    wanted
        .iter()
        .partition(|n| present.iter().any(|d| d.name == **n))
}

/// The devices of `nox input back`: in `back`, owned by a VM (the given one)
fn select_back<'a>(
    back: &[String],
    devices: &'a [UsbDevice],
    only: Option<&str>,
) -> Vec<&'a UsbDevice> {
    devices
        .iter()
        .filter(|d| back.contains(&d.name))
        .filter(|d| !matches!(d.owner.as_str(), "" | "dom0" | "sys-usb"))
        .filter(|d| only.is_none_or(|o| d.owner == o))
        .collect()
}

/// The pairing copy worked: the VM's last line is `exit 0`
fn bt_pipe_ok(out: &str) -> bool {
    out.lines().last() == Some("exit 0")
}

// ---- state and processes --------------------------------------------------

struct Ctx {
    state: PathBuf,
    reg: Registry,
}

/// The exclusive flock on the state's `lock` file, released on drop
struct Lock(File);

impl Drop for Lock {
    fn drop(&mut self) {
        let _ = self.0.unlock();
    }
}

impl Ctx {
    /// Registry and state dir (creates the files `assign`, `input-allowed`)
    fn open() -> Result<Ctx, Error> {
        let state = PathBuf::from(std::env::var("VM_USB_STATE").unwrap_or(STATE_DIR.into()));
        if !state.is_dir() {
            return Err(err(
                ErrorKind::Failed,
                format!("{} missing", state.display()),
            ));
        }
        for f in ["assign", "input-allowed"] {
            OpenOptions::new()
                .create(true)
                .append(true)
                .open(state.join(f))
                .map_err(|e| err(ErrorKind::Failed, format!("{}/{f}: {e}", state.display())))?;
        }
        let reg = registry::section::<Registry>("usb")
            .map_err(|e| err(ErrorKind::Failed, format!("registry section usb: {e:#}")))?;
        Ok(Ctx { state, reg })
    }

    fn lock(&self) -> Result<Lock, Error> {
        let path = self.state.join("lock");
        let f = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
            .map_err(|e| err(ErrorKind::Failed, format!("{}: {e}", path.display())))?;
        f.lock()
            .map_err(|e| err(ErrorKind::Failed, format!("{}: {e}", path.display())))?;
        Ok(Lock(f))
    }

    fn read(&self, file: &str) -> String {
        fs::read_to_string(self.state.join(file)).unwrap_or_default()
    }

    fn write(&self, file: &str, text: &str) {
        let path = self.state.join(file);
        let tmp = self.state.join(format!("{file}.tmp"));
        if fs::write(&tmp, text)
            .and_then(|()| fs::rename(&tmp, &path))
            .is_err()
        {
            eprintln!("nox usb: cannot write {}", path.display());
        }
    }

    fn assign(&self) -> Vec<Assign> {
        parse_assign(&self.read("assign"))
    }

    fn save_assign(&self, a: &[Assign]) {
        self.write("assign", &render_assign(a));
    }

    fn inputs(&self) -> Vec<String> {
        self.read("input-allowed")
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(String::from)
            .collect()
    }

    fn save_inputs(&self, i: &[String]) {
        self.write(
            "input-allowed",
            &i.iter().map(|l| format!("{l}\n")).collect::<String>(),
        );
    }

    /// sys-usb's answer to a command (rc 0), None if it fails
    fn helper(&self, line: &str) -> Option<String> {
        match rpc::command("sys-usb", "usb", line) {
            Some((out, 0)) => Some(out),
            _ => None,
        }
    }

    /// A command to sys-usb whose answer is for people (printed); true if rc 0
    fn helper_run(&self, line: &str) -> bool {
        say_answer(rpc::command("sys-usb", "usb", line))
    }

    /// The same for a VM's usbip service
    fn client(&self, vm: &str, line: &str) -> bool {
        say_answer(rpc::command(vm, "usbip", line))
    }

    /// sys-usb's device list; None if it does not answer
    fn list_devs(&self) -> Option<Vec<Dev>> {
        self.helper("list").map(|t| parse_list(&t))
    }

    fn devs(&self) -> Result<Vec<Dev>, Error> {
        self.list_devs()
            .ok_or_else(|| err(ErrorKind::Unavailable, "sys-usb not reachable"))
    }

    /// usbipd accepts new connections only from VMs with an assignment
    fn sync_allowed(&self, assign: &[Assign]) {
        let Some(have) = self.helper("allowed") else {
            return;
        };
        let have: Vec<String> = have.split_whitespace().map(String::from).collect();
        let (allow, deny) = allowed_diff(&want_ips(assign, &self.reg), &have);
        for ip in allow {
            self.helper_run(&format!("allow {ip}"));
        }
        for ip in deny {
            self.helper_run(&format!("deny {ip}"));
        }
    }

    fn do_attach(&self, busid: &str, bt: bool, vm: &str) -> bool {
        if bt && !copy_pairings(vm) {
            eprintln!("nox usb: pairings not copied to {vm} (no bluez there?)");
        }
        self.helper_run(&format!("bind {busid}")) && self.client(vm, &format!("attach {busid}"))
    }

    fn do_release(&self, busid: &str, vm: &str) {
        if !running(vm).is_empty() {
            self.client(vm, &format!("detach {busid}"));
        }
        self.helper_run(&format!("unbind {busid}"));
    }
}

/// Prints what the domain answered (like the script's rpc_cmd); true if rc 0
fn say_answer(r: Option<(String, i32)>) -> bool {
    match r {
        Some((out, rc)) => {
            if !out.is_empty() {
                out::say(&out::untrusted(&out));
            }
            rc == 0
        }
        None => false,
    }
}

/// systemd invocation of the VM's microvm@ unit (changes on every start);
/// None if it is not running
fn running_id(vm: &str) -> Option<String> {
    let unit = format!("microvm@{vm}");
    if !sys::is_active(&unit) {
        return None;
    }
    let id = sys::output(
        "systemctl",
        ["show", "-p", "InvocationID", "--value", &unit],
    )?;
    Some(id.trim_end_matches('\n').to_string())
}

/// The invocation id, empty if the VM is not running
fn running(vm: &str) -> String {
    running_id(vm).unwrap_or_default()
}

/// Bluetooth adapter: sys-usb's pairings go along (one way). Pipe:
/// `bt-export` to sys-usb's usb service, its answer behind a first line
/// `bt-import` into the VM's usbip service; true if the VM ends with `exit 0`
fn copy_pairings(vm: &str) -> bool {
    let spawn = |service: &str, target: &str| {
        Command::new("nox-rpc")
            .args(["--dom0", service, target])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
    };
    let (Ok(mut export), Ok(mut import)) = (spawn("usb", "sys-usb"), spawn("usbip", vm)) else {
        return false;
    };
    let (Some(mut e_in), Some(mut e_out), Some(mut i_in), Some(mut i_out)) = (
        export.stdin.take(),
        export.stdout.take(),
        import.stdin.take(),
        import.stdout.take(),
    ) else {
        return false;
    };
    let _ = e_in.write_all(b"bt-export\n");
    drop(e_in);
    let feeder = std::thread::spawn(move || {
        let _ = i_in.write_all(b"bt-import\n");
        let _ = std::io::copy(&mut e_out, &mut i_in);
    });
    let mut bytes = Vec::new();
    let _ = i_out.read_to_end(&mut bytes);
    let _ = feeder.join();
    let _ = export.wait();
    let _ = import.wait();
    bt_pipe_ok(&String::from_utf8_lossy(&bytes))
}

// ---- commands -------------------------------------------------------------

/// The devices of sys-usb with their owners (what `nox usb list` shows),
/// for other modules. Errors: unavailable if sys-usb does not answer, failed
/// if the state dir or the registry is missing
pub fn devices() -> Result<Vec<UsbDevice>, Error> {
    let ctx = Ctx::open()?;
    let devs = ctx.devs()?;
    Ok(build_devices(&devs, &ctx.assign(), &ctx.inputs(), &ctx.reg))
}

/// Gives a device (busid, vendor:product or registry name) to a VM like
/// `nox usb attach`: takes the lock, prints the progress line (`attached …`
/// via `out::say`) and returns what happened. Errors: not-found (device or
/// VM), denied (allowedOwners), conflict (attached elsewhere, VM not
/// running), unavailable (sys-usb), failed (the attach failed)
pub fn attach_device(device: &str, vm: &str) -> Result<UsbChange, Error> {
    let ctx = Ctx::open()?;
    let _lock = ctx.lock()?;
    attach_locked(&ctx, device, vm)
}

fn unknown_device(device: &str) -> Error {
    err(
        ErrorKind::NotFound,
        format!("unknown or ambiguous device: {device} (see nox usb list)"),
    )
}

fn attach_locked(ctx: &Ctx, device: &str, vm: &str) -> Result<UsbChange, Error> {
    let devs = ctx.devs()?;
    let d = resolve_dev(&devs, &ctx.reg.devices, device).ok_or_else(|| unknown_device(device))?;
    let target = ctx.reg.resolve_vm(vm).ok_or_else(|| {
        err(
            ErrorKind::NotFound,
            format!("not a VM that takes USB devices: {vm}"),
        )
    })?;
    let vm = target.name.as_str();
    if !ctx.reg.may_attach(&d.vp, vm) {
        return Err(err(
            ErrorKind::Denied,
            format!("{} may not go to {vm} (registry allowedOwners)", d.vp),
        ));
    }
    let change = |kind| UsbChange {
        busid: d.busid.clone(),
        id: d.vp.clone(),
        vm: Some(vm.to_string()),
        change: kind,
    };
    let mut assign = ctx.assign();
    if let Some(cur) = assigned_vm(&assign, &d.busid).filter(|c| *c != "-") {
        if cur == vm && d.status == "2" {
            out::say(&format!("{} is already attached to {vm}", d.busid));
            return Ok(change(UsbChangeKind::AlreadyAttached));
        }
        if cur != vm {
            return Err(err(
                ErrorKind::Conflict,
                format!("{} is attached to {cur}, detach it first", d.busid),
            ));
        }
    }
    let inv =
        running_id(vm).ok_or_else(|| err(ErrorKind::Conflict, format!("{vm} is not running")))?;
    let new = Assign {
        busid: d.busid.clone(),
        vp: d.vp.clone(),
        vm: vm.into(),
        inv,
    };
    set_assign(&mut assign, &d.busid, Some(new));
    ctx.save_assign(&assign);
    let mut inputs = ctx.inputs();
    drop_input(&mut inputs, &d.busid);
    ctx.save_inputs(&inputs);
    ctx.sync_allowed(&assign);
    if ctx.do_attach(&d.busid, d.bt, vm) {
        out::say(&format!("attached {} ({}) to {vm}", d.busid, d.vp));
        Ok(change(UsbChangeKind::Attached))
    } else {
        ctx.do_release(&d.busid, vm);
        set_assign(&mut assign, &d.busid, None);
        ctx.save_assign(&assign);
        ctx.sync_allowed(&assign);
        Err(err(
            ErrorKind::Failed,
            format!("attach of {} to {vm} failed", d.busid),
        ))
    }
}

fn detach_locked(ctx: &Ctx, device: &str) -> Result<UsbChange, Error> {
    let devs = ctx.devs()?;
    let d = resolve_dev(&devs, &ctx.reg.devices, device).ok_or_else(|| unknown_device(device))?;
    let mut assign = ctx.assign();
    let vm = assigned_vm(&assign, &d.busid)
        .filter(|v| !v.is_empty() && *v != "-")
        .map(String::from)
        .ok_or_else(|| {
            err(
                ErrorKind::Conflict,
                format!("{} is not attached to a VM", d.busid),
            )
        })?;
    ctx.do_release(&d.busid, &vm);
    // Stays in sys-usb until unplugged, also with a defaultOwner
    let held = Assign {
        busid: d.busid.clone(),
        vp: d.vp.clone(),
        vm: "-".into(),
        inv: "-".into(),
    };
    set_assign(&mut assign, &d.busid, Some(held));
    ctx.save_assign(&assign);
    ctx.sync_allowed(&assign);
    out::say(&format!(
        "detached {} ({}) from {vm}, back in sys-usb",
        d.busid, d.vp
    ));
    Ok(UsbChange {
        busid: d.busid.clone(),
        id: d.vp.clone(),
        vm: Some(vm),
        change: UsbChangeKind::Detached,
    })
}

fn allow_input_locked(ctx: &Ctx, busid: &str) -> Result<UsbChange, Error> {
    let answer = ctx
        .helper("inputs")
        .ok_or_else(|| err(ErrorKind::Unavailable, "sys-usb not reachable"))?;
    // Lines `eventN vendor:product busid`
    let vp = answer
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            (f.len() >= 3 && f[2] == busid).then(|| f[1].to_string())
        })
        .find(|vp| is_vp(vp))
        .ok_or_else(|| {
            err(
                ErrorKind::NotFound,
                format!("{busid} is no input device in sys-usb"),
            )
        })?;
    let mut inputs = ctx.inputs();
    let line = format!("{busid} {vp}");
    if !inputs.contains(&line) {
        inputs.push(line);
        ctx.save_inputs(&inputs);
    }
    out::say(&format!(
        "input device {busid} ({vp}) goes to dom0 until it is unplugged"
    ));
    Ok(UsbChange {
        busid: busid.into(),
        id: vp,
        vm: None,
        change: UsbChangeKind::InputAllowed,
    })
}

fn detach_device(device: &str) -> Result<UsbChange, Error> {
    let ctx = Ctx::open()?;
    let _lock = ctx.lock()?;
    detach_locked(&ctx, device)
}

/// `nox usb list`
pub fn list() -> ExitCode {
    let o: Outcome<UsbList> = devices().map(|devices| UsbList { devices }).into();
    out::finish("usb list", o, |l| print!("{}", render_list(&l.devices)))
}

/// The device is an input device (registry input whitelist or let in with
/// allow-input): it would grab dom0's keyboard or mouse. Unknown devices and
/// errors count as no; attach reports them itself
fn is_input_device(device: &str) -> bool {
    let Ok(ctx) = Ctx::open() else {
        return false;
    };
    let Ok(devs) = ctx.devs() else {
        return false;
    };
    resolve_dev(&devs, &ctx.reg.devices, device).is_some_and(|d| {
        ctx.reg.default_owner(&d.vp) == Some("host")
            || ctx.inputs().contains(&format!("{} {}", d.busid, d.vp))
    })
}

/// `nox usb attach <device> <vm>`
pub fn attach(device: &str, vm: &str, yes: bool) -> ExitCode {
    if is_input_device(device) {
        let q = format!("Give input device {device} to {vm}?");
        if let Some(code) = out::gate("usb attach", yes, &q) {
            return code;
        }
    }
    out::finish_quiet("usb attach", attach_device(device, vm).into())
}

/// `nox usb detach <device>`
pub fn detach(device: &str) -> ExitCode {
    out::finish_quiet("usb detach", detach_device(device).into())
}

/// `nox usb allow-input <busid>`
pub fn allow_input(busid: &str) -> ExitCode {
    let r = Ctx::open().and_then(|ctx| {
        let _lock = ctx.lock()?;
        allow_input_locked(&ctx, busid)
    });
    out::finish_quiet("usb allow-input", r.into())
}

/// One pass of `auto` (under the lock)
fn round(ctx: &Ctx) {
    let Some(devs) = ctx.list_devs() else {
        return;
    };
    // Assignments: device unplugged, VM stopped or restarted, link lost
    let (mut assign, steps) = prune_assign(&ctx.assign(), &devs, &running);
    for s in steps {
        match s {
            Step::Unplugged {
                busid,
                vp,
                detach_from,
            } => {
                out::say(&format!("{busid} ({vp}) unplugged"));
                if let Some(vm) = detach_from {
                    ctx.client(&vm, &format!("detach {busid}"));
                }
            }
            Step::Restarted { busid, vp, vm } => {
                out::say(&format!(
                    "{vm} stopped or restarted: {busid} ({vp}) back to sys-usb"
                ));
                ctx.helper_run(&format!("unbind {busid}"));
            }
        }
    }
    ctx.save_assign(&assign);
    ctx.sync_allowed(&assign);
    for (a, bt) in to_reattach(&assign, &devs) {
        if ctx.do_attach(&a.busid, bt, &a.vm) {
            out::say(&format!("re-attached {} ({}) to {}", a.busid, a.vp, a.vm));
        }
    }
    // Input devices allowed for dom0: until unplugged
    ctx.save_inputs(&keep_inputs(&ctx.inputs(), &devs));
    // defaultOwner of devices without an assignment
    for d in &devs {
        if assign.iter().any(|a| a.busid == d.busid) {
            continue;
        }
        let Some(def) = ctx.reg.default_owner(&d.vp).map(String::from) else {
            continue;
        };
        if ctx.reg.link(&def).is_none() {
            continue;
        }
        let Some(inv) = running_id(&def) else {
            continue;
        };
        out::say(&format!(
            "attaching {} ({}) to {def} (defaultOwner)",
            d.busid, d.vp
        ));
        assign.push(Assign {
            busid: d.busid.clone(),
            vp: d.vp.clone(),
            vm: def.clone(),
            inv,
        });
        ctx.save_assign(&assign);
        ctx.sync_allowed(&assign);
        if !ctx.do_attach(&d.busid, d.bt, &def) {
            out::say(&format!(
                "attach of {} to {def} failed, next round retries",
                d.busid
            ));
        }
    }
}

/// `nox usb auto`: the loop of the service vm-usb-auto (every 5 s, the lock
/// held per round); returns only on a fatal setup error
pub fn auto() -> ExitCode {
    let ctx = match Ctx::open() {
        Ok(c) => c,
        Err(e) => return out::finish_quiet::<()>("usb auto", Outcome::fail(e.kind, e.message)),
    };
    loop {
        match ctx.lock() {
            Ok(lock) => {
                round(&ctx);
                drop(lock);
            }
            Err(e) => return out::finish_quiet::<()>("usb auto", Outcome::fail(e.kind, e.message)),
        }
        std::thread::sleep(Duration::from_secs(5));
    }
}

/// `nox input to <vm> [--bt]`: the registry's input devices (with --bt the
/// Bluetooth adapter too) that are plugged in go to the VM
pub fn input_to(vm: &str, bt: bool, yes: bool) -> ExitCode {
    let q = format!("Give dom0's keyboard and mouse to {vm}?");
    if let Some(code) = out::gate("input to", yes, &q) {
        return code;
    }
    out::finish_quiet("input to", input_to_run(vm, bt))
}

/// Partial result: the per-device results and a failed error if any failed
fn summary(
    vm: Option<&str>,
    devices: Vec<InputResult>,
    failed: usize,
    what: &str,
) -> Outcome<InputChange> {
    let data = InputChange {
        vm: vm.map(String::from),
        devices,
    };
    if failed > 0 {
        Outcome::partial(
            data,
            ErrorKind::Failed,
            format!("{failed} input device(s) {what}"),
        )
    } else {
        Outcome::ok(data)
    }
}

fn input_result(device: &str, change: InputChangeKind, message: Option<String>) -> InputResult {
    InputResult {
        device: device.into(),
        change,
        message,
    }
}

fn input_to_run(vm: &str, bt: bool) -> Outcome<InputChange> {
    let ctx = match Ctx::open() {
        Ok(c) => c,
        Err(e) => return Outcome::fail(e.kind, e.message),
    };
    let Some(entry) = ctx.reg.input.get(vm) else {
        let possible: Vec<&str> = ctx.reg.input.keys().map(String::as_str).collect();
        return Outcome::fail(
            ErrorKind::Denied,
            format!(
                "no input devices may go to {vm} (registry allowedOwners; possible: {})",
                possible.join(", ")
            ),
        );
    };
    let mut wanted = entry.devices.clone();
    if bt {
        wanted.extend(entry.bluetooth.iter().cloned());
    }
    let present = match devices() {
        Ok(d) => d,
        Err(e) => return Outcome::fail(e.kind, e.message),
    };
    let (_, absent) = select_input(&wanted, &present);
    let mut results = Vec::new();
    let mut failed = 0;
    for d in &wanted {
        if absent.contains(&d) {
            out::say(&format!("{d}: not plugged in, skipped"));
            results.push(input_result(d, InputChangeKind::NotPresent, None));
            continue;
        }
        match attach_device(d, vm) {
            Ok(c) => {
                let kind = if c.change == UsbChangeKind::AlreadyAttached {
                    InputChangeKind::AlreadyAttached
                } else {
                    InputChangeKind::Attached
                };
                results.push(input_result(d, kind, None));
            }
            Err(e) => {
                eprintln!("nox usb attach: {}", e.message);
                failed += 1;
                results.push(input_result(d, InputChangeKind::Failed, Some(e.message)));
            }
        }
    }
    summary(Some(vm), results, failed, &format!("could not go to {vm}"))
}

/// `nox input back [vm]`: the input devices (and Bluetooth adapters) that a
/// VM (the given one) has go back to sys-usb / dom0
pub fn input_back(vm: Option<&str>) -> ExitCode {
    out::finish_quiet("input back", input_back_run(vm))
}

fn input_back_run(only: Option<&str>) -> Outcome<InputChange> {
    let ctx = match Ctx::open() {
        Ok(c) => c,
        Err(e) => return Outcome::fail(e.kind, e.message),
    };
    let present = match devices() {
        Ok(d) => d,
        Err(e) => return Outcome::fail(e.kind, e.message),
    };
    let mut results = Vec::new();
    let mut failed = 0;
    for d in select_back(&ctx.reg.back, &present, only) {
        match detach_device(&d.name) {
            Ok(_) => results.push(input_result(&d.name, InputChangeKind::Detached, None)),
            Err(e) => {
                eprintln!("nox usb detach: {}", e.message);
                failed += 1;
                results.push(input_result(
                    &d.name,
                    InputChangeKind::Failed,
                    Some(e.message),
                ));
            }
        }
    }
    summary(only, results, failed, "could not be taken back")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dev(busid: &str, vp: &str, status: &str, bt: bool, name: &str) -> Dev {
        Dev {
            busid: busid.into(),
            vp: vp.into(),
            status: status.into(),
            bt,
            name: name.into(),
        }
    }

    fn asg(busid: &str, vp: &str, vm: &str, inv: &str) -> Assign {
        Assign {
            busid: busid.into(),
            vp: vp.into(),
            vm: vm.into(),
            inv: inv.into(),
        }
    }

    fn reg() -> Registry {
        serde_json::from_str(
            r#"{"targets":[
                {"name":"chat","short":"c","address":"10.0.0.7","link":"10.2.0.7"},
                {"name":"steam","short":null,"address":"10.0.0.8","link":"10.2.0.8"}],
              "devices":[
                {"id":"046d:c52b","name":"Logitech_Receiver","defaultOwner":"host","allowedOwners":["steam"]},
                {"id":"8087:0033","name":"Intel_BT","defaultOwner":"sys-usb","allowedOwners":["steam","chat"]},
                {"id":"1234:5678","name":"Webcam","defaultOwner":"chat","allowedOwners":[]},
                {"id":"dead:beef","name":"Locked","defaultOwner":null,"allowedOwners":["-"]}],
              "input":{"steam":{"devices":["Logitech_Receiver"],"bluetooth":["Intel_BT"]}},
              "back":["Logitech_Receiver","Intel_BT"]}"#,
        )
        .unwrap()
    }

    #[test]
    fn registry_section() {
        let r = reg();
        assert_eq!(r.targets.len(), 2);
        assert_eq!(r.targets[1].short, None);
        assert_eq!(r.input["steam"].bluetooth, ["Intel_BT"]);
        let none: Registry = serde_json::from_str("{}").unwrap();
        assert_eq!(none, Registry::default());
    }

    #[test]
    fn list_line_validation() {
        let text = "\
1-2 046d:c52b 2 0 Receiver
1-2.3 8087:0033 - 1 Bluetooth_Radio
1-2 046d:c52b 2 0
1-x 046d:c52b 2 0 N
1-2 046D:c52b 2 0 N
1-2 046d:c52b x 0 N
1-2 046d:c52b 2 2 N
1-2 046d:c52b 2 0 bad;name
1-2.3.4 046d:c52b 2 0 a?b
1-2. 046d:c52b 2 0 N
-1 046d:c52b 2 0 N
1-2 046d:c52b 2 0 N extra
";
        let d = parse_list(text);
        let ids: Vec<_> = d.iter().map(|x| x.busid.as_str()).collect();
        assert_eq!(ids, ["1-2", "1-2.3", "1-2.3.4"]);
        assert!(d[1].bt && d[1].status == "-");
        assert!(!is_busid("12") && !is_busid("1-") && !is_busid("1-2..3"));
        assert!(is_vp("0000:ffff") && !is_vp("000:ffff") && !is_vp("0000-ffff"));
    }

    fn devs() -> Vec<Dev> {
        vec![
            dev("1-1", "046d:c52b", "0", false, "Receiver"),
            dev("1-2", "8087:0033", "2", true, "Radio"),
            dev("1-3", "046d:c52b", "0", false, "Receiver"),
            dev("1-4", "1234:5678", "0", false, "Cam"),
        ]
    }

    #[test]
    fn resolving_devices() {
        let r = reg();
        let d = devs();
        assert_eq!(resolve_dev(&d, &r.devices, "1-2").unwrap().busid, "1-2");
        assert_eq!(
            resolve_dev(&d, &r.devices, "8087:0033").unwrap().busid,
            "1-2"
        );
        assert_eq!(
            resolve_dev(&d, &r.devices, "Intel_BT").unwrap().busid,
            "1-2"
        );
        assert_eq!(resolve_dev(&d, &r.devices, "Webcam").unwrap().busid, "1-4");
        // two receivers: vendor:product and registry name are ambiguous
        assert!(resolve_dev(&d, &r.devices, "046d:c52b").is_none());
        assert!(resolve_dev(&d, &r.devices, "Logitech_Receiver").is_none());
        assert!(resolve_dev(&d, &r.devices, "9-9").is_none());
        assert!(resolve_dev(&d, &r.devices, "Locked").is_none());
    }

    #[test]
    fn vms_and_policy() {
        let r = reg();
        assert_eq!(r.resolve_vm("c").unwrap().name, "chat");
        assert_eq!(r.resolve_vm("chat-vm").unwrap().name, "chat");
        assert_eq!(r.resolve_vm("steam").unwrap().link, "10.2.0.8");
        assert!(r.resolve_vm("sys-net").is_none());
        // registry: only allowedOwners; empty list and unknown: any VM; `-`: nobody
        assert!(r.may_attach("8087:0033", "chat"));
        assert!(!r.may_attach("046d:c52b", "chat"));
        assert!(r.may_attach("1234:5678", "steam"));
        assert!(r.may_attach("0001:0002", "steam"));
        assert!(!r.may_attach("dead:beef", "steam"));
        assert_eq!(r.default_owner("1234:5678"), Some("chat"));
        assert_eq!(r.default_owner("dead:beef"), None);
        assert_eq!(r.default_owner("0001:0002"), None);
    }

    #[test]
    fn owners_and_list_text() {
        let r = reg();
        let d = vec![
            dev("1-1", "046d:c52b", "0", false, "Receiver"),
            dev("1-2", "8087:0033", "2", true, "Radio"),
            dev("1-4", "1234:5678", "0", false, "Cam"),
            dev("1-5", "0001:0002", "0", true, "Stick"),
            dev("1-6", "0001:0003", "0", false, "Mouse"),
            dev("1-7", "1234:5678", "0", false, "Cam"),
        ];
        let assign = vec![
            asg("1-2", "8087:0033", "steam", "inv"),
            asg("1-4", "1234:5678", "-", "-"),
            asg("1-5", "0001:0002", "chat", "i2"),
        ];
        let inputs = vec!["1-6 0001:0003".to_string()];
        let u = build_devices(&d, &assign, &inputs, &r);
        let owners: Vec<_> = u.iter().map(owner_text).collect();
        assert_eq!(
            owners,
            [
                "dom0 (input whitelist)",
                "steam",
                "sys-usb",
                "chat",
                "dom0 (allow-input)",
                "sys-usb"
            ]
        );
        assert_eq!(u[0].via, Some(UsbVia::InputWhitelist));
        assert_eq!(u[1].via, Some(UsbVia::Assignment));
        assert_eq!(u[2].via, None);
        assert_eq!(u[4].owner, "dom0");
        assert!(u[0].registered && !u[3].registered);
        assert_eq!(u[0].name, "Logitech_Receiver");
        let text = render_list(&u);
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(
            lines[0],
            "BUSID    ID         NAME                         OWNER"
        );
        assert_eq!(
            lines[1],
            "1-1      046d:c52b  Logitech_Receiver            dom0 (input whitelist)"
        );
        // [bt] only on the unregistered name
        assert!(lines[2].starts_with("1-2      8087:0033  Intel_BT "));
        assert!(lines[4].starts_with("1-5      0001:0002  Stick [bt] "));
        assert!(lines[5].ends_with("dom0 (allow-input)"));
    }

    #[test]
    fn assign_files() {
        let a = parse_assign("1-2 046d:c52b chat inv1\n\n1-3 0001:0002 - -\n1-4 aaaa:bbbb steam\n");
        assert_eq!(a.len(), 3);
        assert_eq!(a[2].inv, "");
        assert_eq!(
            render_assign(&a[..2]),
            "1-2 046d:c52b chat inv1\n1-3 0001:0002 - -\n"
        );
        let mut a = a;
        set_assign(&mut a, "1-2", Some(asg("1-2", "046d:c52b", "steam", "i9")));
        assert_eq!(a.last().unwrap().vm, "steam");
        assert_eq!(a.len(), 3);
        set_assign(&mut a, "1-3", None);
        assert_eq!(a.len(), 2);
        assert_eq!(assigned_vm(&a, "1-2"), Some("steam"));
        assert_eq!(assigned_vm(&a, "9-9"), None);
        let mut i = vec!["1-2 a:b".to_string(), "1-3 c:d".to_string()];
        drop_input(&mut i, "1-2");
        assert_eq!(i, ["1-3 c:d"]);
    }

    #[test]
    fn round_transforms() {
        let d = vec![
            dev("1-1", "046d:c52b", "2", false, "R"),
            dev("1-2", "8087:0033", "0", true, "B"),
            dev("1-3", "0001:0002", "2", false, "S"),
            dev("1-4", "0001:0003", "2", false, "T"),
        ];
        let assign = vec![
            asg("1-1", "046d:c52b", "chat", "inv-chat"), // kept
            asg("1-2", "8087:0033", "steam", "old"),     // steam restarted
            asg("1-9", "aaaa:bbbb", "chat", "inv-chat"), // unplugged, chat runs
            asg("1-8", "aaaa:cccc", "gone", "x"),        // unplugged, VM not running
            asg("1-3", "0001:0002", "-", "-"),           // held in sys-usb
            asg("1-4", "dead:beef", "chat", "inv-chat"), // other device on that busid
        ];
        let running = |vm: &str| match vm {
            "chat" => "inv-chat".to_string(),
            "steam" => "new".to_string(),
            _ => String::new(),
        };
        let (keep, steps) = prune_assign(&assign, &d, &running);
        let kept: Vec<_> = keep.iter().map(|a| a.busid.as_str()).collect();
        assert_eq!(kept, ["1-1", "1-3"]);
        assert_eq!(
            steps,
            vec![
                Step::Restarted {
                    busid: "1-2".into(),
                    vp: "8087:0033".into(),
                    vm: "steam".into()
                },
                Step::Unplugged {
                    busid: "1-9".into(),
                    vp: "aaaa:bbbb".into(),
                    detach_from: Some("chat".into())
                },
                Step::Unplugged {
                    busid: "1-8".into(),
                    vp: "aaaa:cccc".into(),
                    detach_from: None
                },
                Step::Unplugged {
                    busid: "1-4".into(),
                    vp: "dead:beef".into(),
                    detach_from: Some("chat".into())
                },
            ]
        );
        // re-attach: assigned to a VM, not in use (status != 2)
        let ra = to_reattach(
            &[
                asg("1-1", "046d:c52b", "chat", "i"),
                asg("1-2", "8087:0033", "steam", "i"),
                asg("1-3", "0001:0002", "-", "-"),
            ],
            &d,
        );
        assert_eq!(ra.len(), 1);
        assert_eq!(ra[0].0.busid, "1-2");
        assert!(ra[0].1);
        // allow-input list shrinks to the plugged devices
        let inputs = vec![
            "1-1 046d:c52b".to_string(),
            "1-1 ffff:ffff".to_string(),
            "7-7 046d:c52b".to_string(),
        ];
        assert_eq!(keep_inputs(&inputs, &d), ["1-1 046d:c52b"]);
    }

    #[test]
    fn allowed_ips() {
        let r = reg();
        let assign = vec![
            asg("1-1", "a:b", "steam", "i"),
            asg("1-2", "a:c", "steam", "i"),
            asg("1-3", "a:d", "chat", "i"),
            asg("1-4", "a:e", "-", "-"),
            asg("1-5", "a:f", "unknown", "i"),
        ];
        let want = want_ips(&assign, &r);
        assert_eq!(want, ["10.2.0.7", "10.2.0.8"]);
        let have = vec!["10.2.0.8".to_string(), "10.2.0.99".to_string()];
        let (allow, deny) = allowed_diff(&want, &have);
        assert_eq!(allow, ["10.2.0.7"]);
        assert_eq!(deny, ["10.2.0.99"]);
        assert_eq!(allowed_diff(&[], &[]), (vec![], vec![]));
    }

    fn udev(name: &str, owner: &str) -> UsbDevice {
        UsbDevice {
            busid: "1-1".into(),
            id: "a:b".into(),
            name: name.into(),
            registered: true,
            bluetooth: false,
            owner: owner.into(),
            via: None,
        }
    }

    #[test]
    fn input_selection() {
        let present = vec![udev("Logitech_Receiver", "sys-usb"), udev("Other", "chat")];
        let wanted = vec!["Logitech_Receiver".to_string(), "Intel_BT".to_string()];
        let (here, absent) = select_input(&wanted, &present);
        assert_eq!(here, [&wanted[0]]);
        assert_eq!(absent, [&wanted[1]]);

        let back = vec!["Receiver".to_string(), "BT".to_string(), "Kbd".to_string()];
        let devs = vec![
            udev("Receiver", "steam"),
            udev("BT", "sys-usb"),
            udev("Kbd", "dom0"),
            udev("Mouse", "steam"),
            udev("Receiver", "chat"),
        ];
        let all: Vec<_> = select_back(&back, &devs, None)
            .iter()
            .map(|d| d.owner.clone())
            .collect();
        assert_eq!(all, ["steam", "chat"]);
        let only = select_back(&back, &devs, Some("chat"));
        assert_eq!(only.len(), 1);
        assert_eq!(only[0].owner, "chat");
        assert!(select_back(&back, &devs, Some("nobody")).is_empty());
    }

    #[test]
    fn pairing_answer() {
        assert!(bt_pipe_ok("copied\nexit 0\n"));
        assert!(bt_pipe_ok("exit 0"));
        assert!(!bt_pipe_ok("exit 1\n"));
        assert!(!bt_pipe_ok(""));
        assert!(!bt_pipe_ok("exit 0\nmore\n"));
    }

    #[test]
    fn summaries() {
        let ok = summary(Some("steam"), vec![], 0, "x");
        assert!(ok.error.is_none() && ok.data.is_some());
        let bad = summary(None, vec![], 2, "could not be taken back");
        assert_eq!(bad.error.unwrap().kind, ErrorKind::Failed);
        assert!(bad.data.is_some());
    }
}
