//! nox: one command for the NoX tools in dom0.
//!
//! The commands run here, one module each (src/manage.rs, usb.rs, …),
//! except the ones that stay scripts: `update`/`rebuild` (dom0-update,
//! update-all: the builder trust chain), `clip` (vm-clip, a desktop
//! keybinding) and `test` (nox-test, nox.dev.e2e); `ssh` execs ssh.
//! `--json` (src/out.rs, crates/nox-api): one reply on stdout, for the
//! commands that have data; the others refuse it.

use std::ffi::OsString;
use std::process::ExitCode;

use clap::{Args, CommandFactory, Parser, Subcommand};
use nox_api::{vm, ErrorKind};

mod backup;
mod copy;
mod dns;
mod doctor;
mod e2e;
mod fetch;
mod lab;
mod manage;
mod out;
mod printers;
mod pull;
mod registry;
mod rollback;
mod rpc;
mod run;
mod sys;
mod term_filter;
mod usb;

use out::Outcome;
use sys::exec;

#[derive(Parser)]
#[command(
    name = "nox",
    version,
    about = "Manage the NoX domains from dom0",
    long_about = "Manage the NoX domains from dom0.\n\nWithout a command: the running VMs (`nox list --running`)."
)]
struct Cli {
    /// One JSON reply on stdout instead of text (nox-api; commands without
    /// data refuse it)
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    command: Option<Cmd>,
}

/// Which VMs a command applies to. Names and filters combine: names are
/// narrowed by the filters; filters alone pick from all VMs.
#[derive(Args)]
struct Select {
    /// VMs by name
    #[arg(value_name = "VM")]
    vms: Vec<String>,
    #[command(flatten)]
    filter: Filter,
}

#[derive(Args)]
struct Filter {
    /// Only running VMs
    #[arg(long)]
    running: bool,
    /// Only running VMs whose store image differs from the current one
    #[arg(long)]
    stale: bool,
    /// Only VMs of this store group (registry `storeGroup`)
    #[arg(long, value_name = "GROUP")]
    group: Option<String>,
}

impl Select {
    /// The selection manage.rs works on
    fn sel(self) -> manage::Sel {
        manage::Sel {
            names: self.vms,
            running: self.filter.running,
            stale: self.filter.stale,
            group: self.filter.group,
        }
    }
}

/// `--fresh` for start/restart: disposable VMs (registry `disposable`) with
/// their volume images set aside (kept as `*.pre-fresh`)
#[derive(Args)]
struct Fresh {
    /// Disposable VMs only: start without their data volumes (emergency,
    /// e.g. a broken NetworkManager profile in sys-net)
    #[arg(long)]
    fresh: bool,
}

/// The builders of `update`/`rebuild` (defaults: services.dom0-update.parallel,
/// maxJobs, cores)
#[derive(Args)]
struct Builders {
    /// Group builders (nox.builders) building at the same time
    #[arg(long, value_name = "N", value_parser = clap::value_parser!(u8).range(1..100))]
    parallel: Option<u8>,
    /// Nix max-jobs of every builder for this run
    #[arg(long, value_name = "N", value_parser = clap::value_parser!(u16).range(1..1000))]
    max_jobs: Option<u16>,
    /// Nix cores per job of every builder for this run (0: all)
    #[arg(long, value_name = "N", value_parser = clap::value_parser!(u16).range(0..1000))]
    cores: Option<u16>,
    /// Only this group builder (builder-<name> or <name>; repeatable). The
    /// update stops before activating if images are still missing
    #[arg(long = "builder", value_name = "NAME")]
    only: Vec<String>,
}

impl Builders {
    fn args(&self) -> Vec<OsString> {
        let mut a: Vec<OsString> = Vec::new();
        let mut push = |flag: &str, v: String| {
            a.push(flag.into());
            a.push(v.into());
        };
        if let Some(n) = self.parallel {
            push("--parallel", n.to_string());
        }
        if let Some(n) = self.max_jobs {
            push("--max-jobs", n.to_string());
        }
        if let Some(n) = self.cores {
            push("--cores", n.to_string());
        }
        for b in &self.only {
            push("--builder", b.clone());
        }
        a
    }

    /// Every --builder names one of the machine's group builders (registry
    /// `builders`, NoX modules/dom0-update.nix)
    fn check(&self, known: &[String]) -> Result<(), String> {
        for b in &self.only {
            let name = format!("builder-{}", b.strip_prefix("builder-").unwrap_or(b));
            if !known.contains(&name) {
                return Err(if known.is_empty() {
                    format!("--builder {b}: this machine has no group builders (nox.builders)")
                } else {
                    format!(
                        "--builder {b}: no such group builder (known: {})",
                        known.join(", ")
                    )
                });
            }
        }
        Ok(())
    }
}

/// --builder against the machine's group builders; Some: exit with it
fn check_builders(builders: &Builders) -> Option<ExitCode> {
    if builders.only.is_empty() {
        return None;
    }
    let known: Vec<String> = match registry::section("builders") {
        Ok(k) => k,
        Err(e) => {
            eprintln!("nox: {e:#}");
            return Some(ExitCode::from(2));
        }
    };
    builders.check(&known).err().map(|msg| {
        eprintln!("nox: {msg}");
        ExitCode::from(2)
    })
}

#[derive(Subcommand)]
enum Cmd {
    /// List VMs: state, store group, image (ok/stale)
    #[command(visible_alias = "ls")]
    List {
        #[command(flatten)]
        filter: Filter,
    },
    /// Start VMs (a started VM gets its tray apps)
    Start {
        #[command(flatten)]
        sel: Select,
        #[command(flatten)]
        fresh: Fresh,
    },
    /// Stop VMs
    Stop(Select),
    /// Restart VMs (a restarted VM gets its tray apps)
    Restart {
        #[command(flatten)]
        sel: Select,
        #[command(flatten)]
        fresh: Fresh,
    },
    /// Start the ad-hoc disposable `disp` (empty on every start) and open a
    /// program in it, foot by default; `nox stop disp` throws it away.
    /// --from <vm>: the disposable of that VM instead (disp-<vm>, its role,
    /// apps and module, empty; `hasDisposable = true` in vms.nix)
    Disp {
        /// VM whose disposable to use (name or short alias)
        #[arg(long, value_name = "VM")]
        from: Option<String>,
        /// Program and its arguments (default: foot)
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        cmd: Vec<OsString>,
    },
    /// Back up VMs onto the external LUKS backup disk (src/backup.rs): whole
    /// disks per VM, image domain, dom0's ~/.ssh; restore, list, prune, close
    #[command(long_about = BACKUP_ABOUT)]
    Backup(Backup),
    /// Copy a file once from a VM's ~/outbox into dom0 (~/Incoming/<vm>/,
    /// asks first unless -y); without a file, list the outbox
    Pull {
        /// VM name or short alias
        vm: String,
        /// File name in the VM's ~/outbox
        file: Option<String>,
        /// Copy without asking (needed with --json: the question is on the
        /// terminal)
        #[arg(short, long)]
        yes: bool,
    },
    /// Start a program in a VM (GUI programs show up in dom0 over wprs)
    Run {
        /// VM name or short alias
        vm: String,
        /// Program and its arguments
        #[arg(required = true, trailing_var_arg = true, allow_hyphen_values = true)]
        cmd: Vec<OsString>,
    },
    /// Run a shell command in a terminal window of the VM (foot over wprs,
    /// stays open with the output); the builder: over SSH in this terminal
    Exec {
        /// VM name or short alias
        vm: String,
        /// Command and its arguments
        #[arg(required = true, trailing_var_arg = true, allow_hyphen_values = true)]
        cmd: Vec<OsString>,
    },
    /// SSH session to the builder, the only VM with sshd (extra arguments go
    /// to ssh); the other VMs: nox exec (a terminal window in the VM)
    Ssh {
        /// VM name or short alias
        vm: String,
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<OsString>,
    },
    /// Clipboard between dom0 and the VM of the focused window
    Clip {
        #[command(subcommand)]
        action: Clip,
    },
    /// Copy files to a VM (~/Incoming/<source> there), from dom0 or from
    /// another VM: `nox copy [<from-vm>] <to-vm> <path>…` (from a VM when
    /// the first two arguments are VMs; its paths are relative to its home)
    Copy {
        /// Remove the sources after the transfer
        #[arg(short, long = "move")]
        move_: bool,
        /// Only show what would be sent
        #[arg(short = 'n', long)]
        dry_run: bool,
        /// Allow more than the copy limit (bytes)
        #[arg(long, value_name = "BYTES")]
        max: Option<u64>,
        /// [FROM-VM] TO-VM PATH…
        #[arg(required = true, num_args = 2.., value_name = "ARGS")]
        args: Vec<OsString>,
    },
    /// Find the IPP printers in the local network (sys-print scans what
    /// sys-net names; starts sys-print): address, name, model
    Printers {
        /// rofi list; the chosen address goes to the clipboard (Mod+Alt+V)
        #[arg(long)]
        menu: bool,
    },
    /// Update: the builder VM updates the flake inputs (flake.lock as its own
    /// signed commit, pushed), then builds dom0 like `rebuild`; --all: then
    /// the Whonix domains too
    Update {
        /// Also update the image domains (Whonix, apt over Tor)
        #[arg(long)]
        all: bool,
        /// With --all: apt without questions, no kernel restart offer
        #[arg(short = 'y', long, requires = "all")]
        yes: bool,
        /// Activate right away instead of on the next boot
        #[arg(long)]
        switch: bool,
        /// nixosConfiguration to build (default: the script's)
        #[arg(long, value_name = "NAME")]
        machine: Option<String>,
        /// Branch to update and build (default: the script's)
        #[arg(long, value_name = "BRANCH")]
        branch: Option<String>,
        #[command(flatten)]
        builders: Builders,
    },
    /// Rebuild dom0 from the builder VM as the branch is (no new inputs);
    /// --all: then the Whonix domains too; --iso: the installer ISO instead,
    /// from the builder straight to a VM
    Rebuild {
        /// Also update the image domains (Whonix, apt over Tor), no new inputs
        #[arg(long, conflicts_with = "iso")]
        all: bool,
        /// With --all: apt without questions, no kernel restart offer
        #[arg(short = 'y', long, requires = "all")]
        yes: bool,
        /// Activate right away instead of on the next boot
        #[arg(long)]
        switch: bool,
        /// Build the installer ISO and move it to this VM's ~/Incoming/builder
        #[arg(long, value_name = "VM", conflicts_with_all = ["switch", "machine"])]
        iso: Option<String>,
        /// nixosConfiguration to build (default: the script's)
        #[arg(long, value_name = "NAME")]
        machine: Option<String>,
        /// Branch to build (default: the script's)
        #[arg(long, value_name = "BRANCH")]
        branch: Option<String>,
        #[command(flatten)]
        builders: Builders,
    },
    /// dom0's microphone for the VMs with the registry field `microphone`:
    /// on until `off` or the next boot; off ends running recordings
    Mic {
        #[command(subcommand)]
        action: Mic,
    },
    /// sys-net's resolver (every VM and dom0 ask it): where it forwards
    /// to; `native` switches to the network's DHCP DNS until sys-net
    /// restarts (captive portal with nox.dns set), `default` back
    Dns {
        #[command(subcommand)]
        action: Option<DnsCmd>,
    },
    /// USB devices: list, attach to a VM, detach
    Usb {
        #[command(subcommand)]
        action: Usb,
    },
    /// The lab bridge: a labTarget VM (registry) on sys-firewall's vm-lab
    /// while kali tests its apps (gone after a restart of the VM)
    Lab {
        #[command(subcommand)]
        action: Lab,
    },
    /// Keyboard and mouse (optionally the Bluetooth adapter) to a VM and back
    Input {
        #[command(subcommand)]
        action: Input,
    },
    /// The system at a glance (like fastfetch): machine, firmware, system,
    /// hardware with drivers and firmware, VMs
    Fetch {
        /// Leave out what identifies the machine or its owner (serial
        /// numbers, MAC addresses, user, host, config commit): for bug reports
        #[arg(long)]
        share: bool,
    },
    /// Smoke test of the running system (starts nothing, exit 1 on a
    /// failure): the result line and the failures with their details
    Doctor {
        /// -v: every check; -vv: every check with its details
        #[arg(short, action = clap::ArgAction::Count)]
        verbose: u8,
        /// The errors the runs reported (kernel, xl dmesg) are known noise
        /// of this machine from now on: they no longer fail
        #[arg(long, conflicts_with = "verbose")]
        ack: bool,
        /// Mark the kernel/Xen errors shown so far as seen (only this run
        /// moves the marker; others show the errors again)
        #[arg(long, conflicts_with = "ack")]
        mark: bool,
    },
    /// End-to-end checks of the running system (nox.dev.e2e): starts and
    /// stops the test VMs, exit 1 on a failure
    Test {
        /// Scenarios to run (default: all, in order)
        #[arg(value_name = "SCENARIO")]
        scenarios: Vec<String>,
        /// Take the reference screenshots instead of comparing
        #[arg(long)]
        record: bool,
        /// Directory with the reference screenshots (default: from the config)
        #[arg(long, value_name = "DIR")]
        needles: Option<OsString>,
        /// List the scenarios
        #[arg(long, conflicts_with_all = ["record", "needles", "scenarios"])]
        list: bool,
    },
    /// Run a VM from an older system generation or its mark (configuration, not data)
    #[command(
        after_help = "Without --gen/--mark/--unmark/--reset: the generations (and the mark) with a runner for VM.\n\
        A rollback holds over reboots until another system is activated (update, rebuild) or --reset.\n\
        The mark (one per VM) survives nox gc until --unmark."
    )]
    Rollback {
        /// VM name
        vm: String,
        /// Generation whose runner to use, or `mark` (restarts the VM)
        #[arg(long, value_name = "N|mark", value_parser = parse_gen, conflicts_with_all = ["reset", "mark", "unmark"])]
        gen: Option<String>,
        /// Mark the VM's current runner as known good (replaces the last mark)
        #[arg(long, conflicts_with_all = ["reset", "unmark"])]
        mark: bool,
        /// Drop the VM's mark (nox gc may then delete its runner)
        #[arg(long, conflicts_with = "reset")]
        unmark: bool,
        /// Back to the running system's runner (restarts the VM)
        #[arg(long)]
        reset: bool,
        /// Do not ask (needed with --json; the listing never asks)
        #[arg(short, long)]
        yes: bool,
    },
    /// Delete old system generations, then collect garbage
    Gc {
        /// Generations to keep
        #[arg(long, value_name = "N", default_value_t = 3)]
        keep: u32,
        /// Only show what would be deleted
        #[arg(short = 'n', long)]
        dry_run: bool,
        /// Do not ask (needed with --json)
        #[arg(short, long)]
        yes: bool,
    },
    /// The most useful xl/Xen commands: pick one by number, edit it, run it
    Xen(Pick),
    /// The most useful nix/NixOS commands: pick one by number, edit it, run it
    Nix(Pick),
    /// The most useful admin commands: pick one by number, edit it, run it
    Root(Pick),
    /// Filter untrusted terminal output (stdin -> stdout): only text and the
    /// sequences that draw pass (dom0-update, builder output)
    #[command(hide = true)]
    TermFilter {
        /// Also drop the lines the builders print for their step timing
        /// (`builder-build: timing …`, `builder-images: timing …`)
        #[arg(long)]
        drop_timing: bool,
    },
}

/// `nox backup --help`: what a target is and the generations
const BACKUP_ABOUT: &str =
    "Back up VMs onto the external LUKS backup disk (README \"Backup\").\n\n\
    Whole disks: a VM's disks, an image domain's image, dom0's ~/.ssh, the builder's key.\n\
    Every run is a generation named by its start time, e.g. 2026-10-21_201500.\n\
    The disk stays open and disp-backup keeps running after a run (the next run reuses it); `nox backup close` unmounts and stops it.";

/// `nox backup`: the arguments are checked here, the work is src/backup.rs
/// (README "Backup" explains every case)
#[derive(Args)]
#[command(
    args_conflicts_with_subcommands = true,
    subcommand_negates_reqs = true,
    arg_required_else_help = true,
    after_long_help = "Examples:\n  \
      nox backup coding chat                all disks of coding and chat\n  \
      nox backup coding:home,var            only these disks of coding\n  \
      nox backup whonix-workstation         an image domain (its disk: image)\n  \
      nox backup dom0 builder               dom0's ~/.ssh, the builder's key\n  \
      nox backup --level 9 coding           smaller files, much slower\n  \
      nox backup --all                      the VMs with registry `backup` and dom0\n  \
      nox backup restore coding             see: nox backup restore help\n  \
      nox backup disks --all                show what a backup would take (backs up nothing)\n  \
      nox backup list                       all generations, free space\n  \
      nox backup prune --keep 2 -n          see: nox backup prune help\n  \
      nox backup close                      unmount the disk, stop disp-backup"
)]
struct Backup {
    #[command(subcommand)]
    action: Option<BackupCmd>,
    #[command(flatten)]
    sel: BackupSel,
    /// zstd level: 1 (fast, big) .. 19 (slow, small), default 3
    #[arg(long, value_name = "N", value_parser = clap::value_parser!(u8).range(1..=19))]
    level: Option<u8>,
}

/// Names or --all, exactly one of them
#[derive(Args)]
#[group(required = true, multiple = false)]
struct BackupSel {
    /// A VM (all its disks), VM:DISK,DISK, an image domain, dom0, builder
    /// (list them: `nox backup disks --all`)
    #[arg(value_name = "TARGET")]
    targets: Vec<String>,
    /// Backup/restore: the VMs with registry `backup` (not sys-*, disposables,
    /// steam) and dom0. disks: every target, image domains included
    #[arg(long)]
    all: bool,
}

#[derive(Subcommand)]
enum BackupCmd {
    /// Put a backup back: replaces the disks (asks first, VM stopped)
    #[command(after_long_help = "Examples:\n  \
      nox backup restore coding chat                       all disks, newest generation\n  \
      nox backup restore coding:home                       one disk\n  \
      nox backup restore --from 2026-10-21_201500 coding   a specific generation\n  \
      nox backup restore --all                             the VMs with registry `backup` and dom0\n  \
      nox backup restore dom0 builder                      only unpacked to ~/nox-restore; prints how to put them back")]
    Restore {
        /// Generation to restore (default: the newest; names: nox backup list)
        #[arg(long, value_name = "GEN", value_parser = generation)]
        from: Option<String>,
        #[command(flatten)]
        sel: BackupSel,
    },
    /// Show the disks a backup would take, with used and total size (backs up nothing)
    #[command(
        after_long_help = "Shows what a backup would read: one line per target, \
      each disk with its used space and its size, plus a total.\n\
      Only used space is backed up (before compression). The disk names are \
      the ones nox backup VM:DISK takes.\n\
      Nothing is backed up, the backup disk is not opened.\n\n\
      Examples:\n  \
      nox backup disks coding               the disks of coding\n  \
      nox backup disks --all                every target, also those nox backup --all skips"
    )]
    Disks {
        #[command(flatten)]
        sel: BackupSel,
    },
    /// All generations on the disk and the free space
    List,
    /// Unmount and lock the backup disk, stop disp-backup (a run leaves it open)
    #[command(after_long_help = "Examples:\n  \
      nox backup close                      after the last backup or restore")]
    Close,
    /// Delete old generations: all but the newest KEEP per target
    #[command(after_long_help = "Examples:\n  \
      nox backup prune --keep 2 -n          only show what would go\n  \
      nox backup prune --keep 2             all targets\n  \
      nox backup prune --keep 1 coding      only coding")]
    Prune {
        /// Generations to keep per target (0: all go, asks first)
        #[arg(long, value_name = "N", value_parser = clap::value_parser!(u32))]
        keep: u32,
        /// Only show what would be deleted
        #[arg(short = 'n', long)]
        dry_run: bool,
        /// Only these targets (default: all)
        #[arg(value_name = "TARGET")]
        targets: Vec<String>,
    },
}

/// `--from`: a generation name like 2026-10-21_201500
fn generation(s: &str) -> Result<String, String> {
    let ok = s.len() == 17
        && s.char_indices().all(|(i, c)| match i {
            4 | 7 => c == '-',
            10 => c == '_',
            _ => c.is_ascii_digit(),
        });
    if ok {
        Ok(s.into())
    } else {
        Err("a generation like 2026-10-21_201500 (names: nox backup list)".into())
    }
}

/// `nox rollback --gen`: a system generation number or `mark`
fn parse_gen(s: &str) -> Result<String, String> {
    if s == "mark" || (!s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())) {
        Ok(s.into())
    } else {
        Err("a generation number or `mark` (list: nox rollback <vm>)".into())
    }
}

/// What `nox backup …` asks for (src/backup.rs does it)
fn backup_req(b: Backup) -> backup::Req {
    use backup::{Req, Sel};
    let sel = |s: BackupSel| {
        if s.all {
            Sel::All
        } else {
            Sel::Names(s.targets)
        }
    };
    match b.action {
        None => Req::Backup {
            sel: sel(b.sel),
            level: b.level.unwrap_or(3),
        },
        Some(BackupCmd::Restore { from, sel: s }) => Req::Restore { from, sel: sel(s) },
        Some(BackupCmd::Disks { sel: s }) => Req::Disks(sel(s)),
        Some(BackupCmd::List) => Req::List,
        Some(BackupCmd::Close) => Req::Close,
        Some(BackupCmd::Prune {
            keep,
            dry_run,
            targets,
        }) => Req::Prune {
            keep,
            dry_run,
            targets,
        },
    }
}

/// `nox <cmd>… help` = `nox <cmd>… --help`: the word `help` as the last
/// argument, right after subcommand names (`nox backup restore help`,
/// `nox usb attach help`). `nox help [cmd]` is clap's own.
fn help_word(mut args: Vec<OsString>) -> Vec<OsString> {
    let mut cmd = Cli::command();
    let mut i = 1;
    while i < args.len() {
        let Some(a) = args[i].to_str() else { break };
        if a == "help" && i > 1 && i + 1 == args.len() {
            args[i] = "--help".into();
            break;
        }
        match cmd.find_subcommand(a) {
            Some(sub) => {
                let sub = sub.clone();
                cmd = sub;
                i += 1;
            }
            None => break,
        }
    }
    args
}

/// A command list from /etc/nox/commands (section `## <group>`)
#[derive(Args)]
struct Pick {
    /// Entry number; without it the list is shown and asks for one
    n: Option<usize>,
}

#[derive(Subcommand)]
enum Clip {
    /// The focused window's clipboard (its VM or dom0) into dom0's store (Mod+Alt+C)
    Copy,
    /// dom0's store into the focused window's clipboard (Mod+Alt+V)
    Paste,
}

#[derive(Subcommand)]
enum Mic {
    /// Let the VMs record (nox-pulse-mic, dom0/vm-audio.nix)
    On,
    /// No more recording; running recordings end
    Off,
    /// on or off
    Status,
}

#[derive(Subcommand)]
enum DnsCmd {
    /// The DNS servers the network hands out (DHCP), until sys-net restarts
    Native,
    /// Back to nox.dns (DoH, own servers or the network's DNS)
    Default,
}

/// The microphone server's unit (NoX dom0/vm-audio.nix)
const MIC_UNIT: &str = "nox-pulse-mic.service";

fn mic(action: Mic) -> ExitCode {
    let on = || sys::run("systemctl", ["--user", "is-active", "--quiet", MIC_UNIT]) == 0;
    let (command, verb) = match action {
        Mic::On => ("mic on", "start"),
        Mic::Off => ("mic off", "stop"),
        Mic::Status => {
            return out::finish("mic status", Outcome::ok(vm::Mic { on: on() }), |m| {
                println!("{}", if m.on { "on" } else { "off" })
            });
        }
    };
    let o = match sys::run("systemctl", ["--user", verb, MIC_UNIT]) {
        0 => Outcome::ok(vm::Mic { on: on() }),
        c => Outcome::fail(
            ErrorKind::Failed,
            format!("systemctl --user {verb} {MIC_UNIT} failed (exit {c})"),
        ),
    };
    out::finish_quiet(command, o)
}

#[derive(Subcommand)]
enum Usb {
    /// Devices and their owners
    #[command(visible_alias = "ls")]
    List,
    /// Give a device to a VM
    Attach {
        /// busid, vendor:product or registry name
        device: String,
        /// VM name
        vm: String,
        /// Do not ask for an input device (needed with --json)
        #[arg(short, long)]
        yes: bool,
    },
    /// Take a device back from its VM
    Detach {
        /// busid, vendor:product or registry name
        device: String,
    },
    /// Let an input device into dom0 until it is unplugged
    AllowInput {
        /// busid
        busid: String,
    },
    /// Keep the assignments (defaultOwner, VM restarts, unplugging): the
    /// loop of the service vm-usb-auto
    #[command(hide = true)]
    Auto,
}

#[derive(Subcommand)]
enum Lab {
    /// Lab targets and which are on the bridge (address from kali)
    #[command(visible_aliases = ["ls", "status"])]
    List,
    /// Hang a running lab target on the lab bridge
    Attach {
        /// VM name or short alias
        vm: String,
    },
    /// Take it off the lab bridge
    Detach {
        /// VM name or short alias
        vm: String,
    },
}

#[derive(Subcommand)]
enum Input {
    /// Give dom0's keyboard and mouse to a VM (the registry's allowedOwners)
    To {
        /// VM name
        vm: String,
        /// Also the Bluetooth adapter (controllers)
        #[arg(long)]
        bt: bool,
        /// Do not ask (needed with --json)
        #[arg(short, long)]
        yes: bool,
    },
    /// Take them back to dom0 (from VM, default: wherever they are)
    Back {
        /// VM name
        vm: Option<String>,
    },
}

/// The script of `nox update` / `nox rebuild`: with --all the full update
/// (update-all takes dom0-update's arguments and passes them on)
fn build_program(all: bool) -> &'static str {
    if all {
        "update-all"
    } else {
        "dom0-update"
    }
}

/// update-all's own flag (requires --all, so it never reaches dom0-update)
fn yes_arg(yes: bool) -> Option<OsString> {
    yes.then(|| "--yes".into())
}

/// dom0-update's arguments for `nox update` / `nox rebuild`
fn build_args(
    switch: bool,
    iso: Option<String>,
    machine: Option<String>,
    branch: Option<String>,
) -> Vec<OsString> {
    let mut a: Vec<OsString> = Vec::new();
    if switch {
        a.push("--switch".into());
    }
    if let Some(vm) = iso {
        a.push("--iso".into());
        a.push(vm.into());
    }
    if let Some(m) = machine {
        a.push("--machine".into());
        a.push(m.into());
    }
    if let Some(b) = branch {
        a.push("--branch".into());
        a.push(b.into());
    }
    a
}

fn vm_action(action: vm::VmAction, sel: Select, fresh: bool) -> ExitCode {
    manage::act(action, &sel.sel(), fresh)
}

/// Where `nox xen|nix|root` read their entries (NixOS module programs.nox)
const COMMANDS_FILE: &str = "/etc/nox/commands";

/// One entry: the command line and its description (after the last " # ")
#[derive(Debug, PartialEq)]
struct Entry {
    cmd: String,
    desc: String,
}

/// Entries of `## <group>` in the commands file. Lines are `cmd # desc`;
/// blank lines and other `#` lines are skipped; a group may appear in
/// several sections (extra entries appended by the configuration).
fn entries(text: &str, group: &str) -> Vec<Entry> {
    let mut inside = false;
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if let Some(name) = line.strip_prefix("## ") {
            inside = name.trim() == group;
            continue;
        }
        if !inside || line.is_empty() || line.starts_with('#') {
            continue;
        }
        let (cmd, desc) = match line.rsplit_once(" # ") {
            Some((c, d)) => (c.trim(), d.trim()),
            None => (line, ""),
        };
        out.push(Entry {
            cmd: cmd.into(),
            desc: desc.into(),
        });
    }
    out
}

/// `nox xen|nix|root [n]`: list the group, take a number, then let bash
/// edit the line (readline, prefilled like pcmd; placeholders `<…>` are
/// replaced by hand), add it to the history and run it
fn pick(group: &str, p: Pick) -> ExitCode {
    let path = std::env::var("NOX_COMMANDS").unwrap_or_else(|_| COMMANDS_FILE.into());
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("nox: {path}: {e}");
            return ExitCode::from(2);
        }
    };
    let list = entries(&text, group);
    if list.is_empty() {
        eprintln!("nox: no entries under \"## {group}\" in {path}");
        return ExitCode::from(2);
    }
    let n = match p.n {
        Some(n) => n,
        None => {
            let width = list
                .iter()
                .map(|e| e.cmd.chars().count())
                .max()
                .unwrap_or(0);
            for (i, e) in list.iter().enumerate() {
                println!("{:>3}  {:<width$}  {}", i + 1, e.cmd, e.desc);
            }
            eprint!("> ");
            let mut answer = String::new();
            if std::io::stdin().read_line(&mut answer).is_err() {
                return ExitCode::from(130);
            }
            match answer.trim() {
                "" => return ExitCode::SUCCESS,
                a => match a.parse() {
                    Ok(n) => n,
                    Err(_) => {
                        eprintln!("nox: not a number: {a}");
                        return ExitCode::from(2);
                    }
                },
            }
        }
    };
    let Some(entry) = n.checked_sub(1).and_then(|i| list.get(i)) else {
        eprintln!("nox: no entry {n} (1-{})", list.len());
        return ExitCode::from(2);
    };
    // Empty line or Ctrl+C: nothing runs. NOX_HISTORY_OUT (set by the `nox`
    // shell function in dom0): the line goes there and the calling shell
    // adds it to its own history (`history -s`); without it, to HISTFILE
    // (seen by new shells only)
    let script = r#"read -r -e -i "$1" -p '> ' c || exit 130
[ -n "$c" ] || exit 0
if [ -n "${NOX_HISTORY_OUT:-}" ]; then
  printf '%s\n' "$c" >"$NOX_HISTORY_OUT"
else
  printf '%s\n' "$c" >>"${HISTFILE:-$HOME/.bash_history}"
fi
eval "$c""#;
    exec("bash", ["-c", script, "nox", entry.cmd.as_str()])
}

/// `nox disp [--from <vm>] [cmd…]`: start the disposable (`disp`, or `disp-<vm>`,
/// the registry entry NoX adds for `hasDisposable`), wait for its relay and
/// run cmd in it (foot by default).
/// A disposable that is down starts only if Xen has its boot memory free:
/// otherwise systemd retried the start for minutes ("can't allocate low
/// memory", 2026-10-28)
fn disp(from: Option<String>, cmd: Vec<OsString>) -> ExitCode {
    let domains = match registry::domains() {
        Ok(d) => d,
        Err(e) => {
            eprintln!("nox: {e:#}");
            return ExitCode::from(1);
        }
    };
    let vm = match from {
        Some(base) => {
            let name = registry::find(&domains, &base).map_or(base.clone(), |d| d.name.clone());
            let vm = format!("disp-{name}");
            if registry::find(&domains, &vm).is_none() {
                eprintln!("nox: {base} has no disposable (hasDisposable = true in vms.nix)");
                return ExitCode::from(1);
            }
            vm
        }
        None => "disp".to_string(),
    };
    if let Some(d) = registry::find(&domains, &vm) {
        if let Err(msg) = memory_for(d) {
            eprintln!("nox: {msg}");
            return ExitCode::from(1);
        }
    }
    let started = manage::act_one(nox_api::vm::VmAction::Start, &vm);
    if !started.ok {
        if let Some(m) = started.message {
            eprintln!("nox: {m}");
        }
        return ExitCode::from(1);
    }
    // A fresh disposable needs its volumes made and a boot: wait for its relay
    let marker = format!("/run/nox-relay/{vm}.ready");
    let mut ready = false;
    for _ in 0..240 {
        if std::path::Path::new(&marker).exists() {
            ready = true;
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(500));
    }
    if !ready {
        eprintln!("nox: {vm} did not become ready within 120 s");
        return ExitCode::from(1);
    }
    let cmd = if cmd.is_empty() {
        vec![OsString::from("foot")]
    } else {
        cmd
    };
    run::main(false, &vm, &cmd)
}

/// Xen's free memory (MiB) is enough for `d`'s boot memory, or it runs
/// already. Unknown (no sudo rule, no xl): the start is tried
fn memory_for(d: &registry::Domain) -> Result<(), String> {
    let Some(need) = d.memory else { return Ok(()) };
    if sys::is_active(&d.service()) {
        return Ok(());
    }
    let free = sys::output("sudo", ["-n", "xl", "info", "free_memory"])
        .and_then(|s| s.trim().parse::<u64>().ok());
    match free {
        Some(free) => enough_memory(&d.name, need, free),
        None => Ok(()),
    }
}

/// Boot memory plus a little for Xen's own tables
fn enough_memory(vm: &str, need: u64, free: u64) -> Result<(), String> {
    const MARGIN: u64 = 64;
    if free >= need + MARGIN {
        Ok(())
    } else {
        Err(format!(
            "{vm} needs {need} MiB, Xen has {free} MiB free: stop a VM first (nox list --running, nox stop <vm>)"
        ))
    }
}

/// The commands with a JSON reply (nox-api); the others refuse --json
fn has_json(cmd: &Cmd) -> bool {
    match cmd {
        Cmd::List { .. }
        | Cmd::Start { .. }
        | Cmd::Stop(_)
        | Cmd::Restart { .. }
        | Cmd::Pull { .. }
        | Cmd::Copy { .. }
        | Cmd::Mic { .. }
        | Cmd::Dns { .. }
        | Cmd::Lab { .. }
        | Cmd::Input { .. }
        | Cmd::Doctor { .. }
        | Cmd::Fetch { .. }
        | Cmd::Test { .. }
        | Cmd::Rollback { .. }
        | Cmd::Gc { .. } => true,
        Cmd::Printers { menu } => !menu,
        Cmd::Usb { action } => !matches!(action, Usb::Auto),
        Cmd::Backup(b) => matches!(
            b.action,
            Some(BackupCmd::List | BackupCmd::Disks { .. } | BackupCmd::Close)
                | Some(BackupCmd::Prune { dry_run: true, .. })
        ),
        Cmd::Disp { .. }
        | Cmd::Run { .. }
        | Cmd::Exec { .. }
        | Cmd::Ssh { .. }
        | Cmd::Clip { .. }
        | Cmd::Update { .. }
        | Cmd::Rebuild { .. }
        | Cmd::Xen(_)
        | Cmd::Nix(_)
        | Cmd::Root(_)
        | Cmd::TermFilter { .. } => false,
    }
}

/// The subcommand words of a parsed command line, e.g. `usb attach`
fn words(m: &clap::ArgMatches) -> String {
    let mut w = Vec::new();
    let mut cur = m;
    while let Some((name, sub)) = cur.subcommand() {
        w.push(name);
        cur = sub;
    }
    w.join(" ")
}

/// argv for clap, with the subcommand words; a parse error under --json
/// becomes a usage reply
fn parse_cli(args: Vec<OsString>) -> Result<(Cli, String), ExitCode> {
    use clap::FromArgMatches;
    let json = args.iter().any(|a| a == "--json");
    let parsed = Cli::command()
        .try_get_matches_from(help_word(args))
        .and_then(|m| Ok((Cli::from_arg_matches(&m)?, words(&m))));
    match parsed {
        Ok(p) => Ok(p),
        Err(e)
            if json
                && !matches!(
                    e.kind(),
                    clap::error::ErrorKind::DisplayHelp
                        | clap::error::ErrorKind::DisplayVersion
                        | clap::error::ErrorKind::DisplayHelpOnMissingArgumentOrSubcommand
                ) =>
        {
            out::set_json(true);
            let msg = e.render().to_string();
            let first = msg
                .lines()
                .next()
                .unwrap_or("")
                .trim_start_matches("error: ");
            Err(out::finish_quiet::<()>(
                "",
                Outcome::fail(ErrorKind::Usage, first),
            ))
        }
        Err(e) => e.exit(),
    }
}

fn main() -> ExitCode {
    sys::default_sigpipe();
    let args: Vec<OsString> = std::env::args_os().collect();
    let (cli, name) = match parse_cli(args) {
        Ok(p) => p,
        Err(code) => return code,
    };
    out::set_json(cli.json);
    if cli.json && cli.command.as_ref().is_some_and(|c| !has_json(c)) {
        return out::finish_quiet::<()>(
            &name,
            Outcome::fail(ErrorKind::Usage, format!("nox {name} has no --json output")),
        );
    }
    let Some(cmd) = cli.command else {
        return manage::list(&manage::Sel {
            running: true,
            ..manage::Sel::default()
        });
    };
    match cmd {
        Cmd::List { filter } => manage::list(&manage::Sel {
            names: Vec::new(),
            running: filter.running,
            stale: filter.stale,
            group: filter.group,
        }),
        Cmd::Start { sel, fresh } => vm_action(vm::VmAction::Start, sel, fresh.fresh),
        Cmd::Stop(sel) => vm_action(vm::VmAction::Stop, sel, false),
        Cmd::Restart { sel, fresh } => vm_action(vm::VmAction::Restart, sel, fresh.fresh),
        Cmd::Disp { from, cmd } => disp(from, cmd),
        Cmd::Backup(b) => backup::main(backup_req(b)),
        Cmd::Pull { vm, file, yes } => pull::main(&vm, file.as_deref(), yes),
        Cmd::Run { vm, cmd } => run::main(false, &vm, &cmd),
        Cmd::Exec { vm, cmd } => run::main(true, &vm, &cmd),
        Cmd::Ssh { vm, args } => {
            let mut a: Vec<OsString> = vec![vm.into()];
            a.extend(args);
            exec("ssh", a)
        }
        Cmd::Clip { action } => exec(
            "vm-clip",
            [match action {
                Clip::Copy => "copy",
                Clip::Paste => "paste",
            }],
        ),
        Cmd::Copy {
            move_,
            dry_run,
            max,
            args,
        } => copy::main(copy::Req {
            move_,
            dry_run,
            max,
            args,
        }),
        Cmd::Printers { menu } => printers::main(menu),
        Cmd::Update {
            all,
            yes,
            switch,
            machine,
            branch,
            builders,
        } => {
            if let Some(rc) = check_builders(&builders) {
                return rc;
            }
            let mut a: Vec<OsString> = vec!["--bump".into()];
            a.extend(build_args(switch, None, machine, branch));
            a.extend(builders.args());
            a.extend(yes_arg(yes));
            exec(build_program(all), a)
        }
        Cmd::Rebuild {
            all,
            yes,
            switch,
            iso,
            machine,
            branch,
            builders,
        } => {
            if let Some(rc) = check_builders(&builders) {
                return rc;
            }
            let mut a = build_args(switch, iso, machine, branch);
            a.extend(builders.args());
            a.extend(yes_arg(yes));
            exec(build_program(all), a)
        }
        Cmd::Mic { action } => mic(action),
        Cmd::Dns { action } => dns::main(match action {
            None => dns::Action::Status,
            Some(DnsCmd::Native) => dns::Action::Native,
            Some(DnsCmd::Default) => dns::Action::Default,
        }),
        Cmd::Usb { action } => match action {
            Usb::List => usb::list(),
            Usb::Attach { device, vm, yes } => usb::attach(&device, &vm, yes),
            Usb::Detach { device } => usb::detach(&device),
            Usb::AllowInput { busid } => usb::allow_input(&busid),
            Usb::Auto => usb::auto(),
        },
        Cmd::Lab { action } => match action {
            Lab::List => lab::list(),
            Lab::Attach { vm } => lab::attach(&vm),
            Lab::Detach { vm } => lab::detach(&vm),
        },
        Cmd::Input { action } => match action {
            Input::To { vm, bt, yes } => usb::input_to(&vm, bt, yes),
            Input::Back { vm } => usb::input_back(vm.as_deref()),
        },
        Cmd::Fetch { share } => fetch::main(share),
        Cmd::Doctor { verbose, ack, mark } => {
            if ack {
                doctor::ack()
            } else {
                doctor::run_doctor(verbose, mark)
            }
        }
        Cmd::Test {
            scenarios,
            record,
            needles,
            list,
        } => {
            let mut a: Vec<OsString> = Vec::new();
            if list {
                a.push("--list".into());
            }
            if record {
                a.push("--record".into());
            }
            if let Some(dir) = needles {
                a.extend(["--needles".into(), dir]);
            }
            if cli.json {
                a.push("--json".into());
            }
            a.extend(scenarios.into_iter().map(OsString::from));
            if cli.json {
                e2e::json(&a, list)
            } else {
                exec("nox-test", a)
            }
        }
        Cmd::Rollback {
            vm,
            gen,
            mark,
            unmark,
            reset,
            yes,
        } => {
            let op = if let Some(g) = gen {
                rollback::Op::Gen(g)
            } else if mark {
                rollback::Op::Mark
            } else if unmark {
                rollback::Op::Unmark
            } else if reset {
                rollback::Op::Reset
            } else {
                rollback::Op::List
            };
            rollback::main(&vm, op, yes)
        }
        Cmd::Gc { keep, dry_run, yes } => rollback::gc(keep, dry_run, yes),
        Cmd::Xen(p) => pick("xen", p),
        Cmd::Nix(p) => pick("nix", p),
        Cmd::Root(p) => pick("root", p),
        Cmd::TermFilter { drop_timing } => term_filter::main(drop_timing),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cli_is_consistent() {
        Cli::command().debug_assert();
    }

    #[test]
    fn rollback_gen() {
        for (arg, ok) in [
            ("720", true),
            ("mark", true),
            ("", false),
            ("7x", false),
            ("-1", false),
        ] {
            assert_eq!(parse_gen(arg).is_ok(), ok, "{arg:?}");
        }
        let cli = Cli::try_parse_from(["nox", "rollback", "steam", "--gen", "mark"]).unwrap();
        let Some(Cmd::Rollback {
            vm,
            gen,
            mark,
            unmark,
            reset,
            yes,
        }) = cli.command
        else {
            panic!("not rollback")
        };
        assert_eq!(
            (vm.as_str(), gen.as_deref(), mark, unmark, reset, yes),
            ("steam", Some("mark"), false, false, false, false)
        );
        assert!(Cli::try_parse_from(["nox", "rollback", "steam", "--mark", "--reset"]).is_err());
        let cli = Cli::try_parse_from(["nox", "rollback", "steam", "--unmark"]).unwrap();
        assert!(matches!(
            cli.command,
            Some(Cmd::Rollback {
                unmark: true,
                mark: false,
                ..
            })
        ));
        for other in [["--mark"], ["--reset"]] {
            let mut a = vec!["nox", "rollback", "steam", "--unmark"];
            a.extend(other);
            assert!(Cli::try_parse_from(a).is_err(), "{other:?}");
        }
        assert!(
            Cli::try_parse_from(["nox", "rollback", "steam", "--unmark", "--gen", "mark"]).is_err()
        );
        let cli = Cli::try_parse_from(["nox", "rollback", "steam", "--reset", "-y"]).unwrap();
        assert!(matches!(
            cli.command,
            Some(Cmd::Rollback {
                reset: true,
                yes: true,
                ..
            })
        ));
        // The listing takes -y too (it never asks)
        assert!(Cli::try_parse_from(["nox", "rollback", "steam", "--yes"]).is_ok());
        assert!(Cli::try_parse_from(["nox", "snapshot", "steam"]).is_err());
    }

    #[test]
    fn confirmed_commands_take_yes() {
        let yes = |a: &[&str]| -> bool {
            let mut v = vec!["nox"];
            v.extend(a);
            match Cli::try_parse_from(v).unwrap().command {
                Some(Cmd::Gc { yes, .. }) => yes,
                Some(Cmd::Input {
                    action: Input::To { yes, .. },
                }) => yes,
                Some(Cmd::Usb {
                    action: Usb::Attach { yes, .. },
                }) => yes,
                _ => panic!("unexpected command"),
            }
        };
        assert!(!yes(&["gc"]));
        assert!(yes(&["gc", "-y"]));
        assert!(yes(&["gc", "--keep", "2", "--yes"]));
        assert!(yes(&["gc", "-n", "-y"]));
        assert!(!yes(&["input", "to", "steam"]));
        assert!(yes(&["input", "to", "steam", "--bt", "-y"]));
        assert!(!yes(&["usb", "attach", "1-2", "chat"]));
        assert!(yes(&["usb", "attach", "1-2", "chat", "--yes"]));
    }

    #[test]
    fn input_to_and_back() {
        let cli = Cli::try_parse_from(["nox", "input", "to", "steam", "--bt"]).unwrap();
        let Some(Cmd::Input {
            action: Input::To { vm, bt, .. },
        }) = cli.command
        else {
            panic!("not input to")
        };
        assert_eq!(vm, "steam");
        assert!(bt);
        let cli = Cli::try_parse_from(["nox", "input", "back"]).unwrap();
        let Some(Cmd::Input {
            action: Input::Back { vm },
        }) = cli.command
        else {
            panic!("not input back")
        };
        assert_eq!(vm, None);
    }

    #[test]
    fn disp_memory() {
        assert!(enough_memory("disp-net", 3072, 5520).is_ok());
        let e = enough_memory("disp-net", 3072, 2400).unwrap_err();
        assert!(e.contains("3072 MiB") && e.contains("2400 MiB free"));
        // Xen's own tables: not exactly the boot size
        assert!(enough_memory("disp", 2048, 2048).is_err());
    }

    #[test]
    fn mic_commands() {
        for (word, want) in [("on", "On"), ("off", "Off"), ("status", "Status")] {
            let cli = Cli::try_parse_from(["nox", "mic", word]).unwrap();
            let Some(Cmd::Mic { action }) = cli.command else {
                panic!("not mic")
            };
            let got = match action {
                Mic::On => "On",
                Mic::Off => "Off",
                Mic::Status => "Status",
            };
            assert_eq!(got, want);
        }
        assert!(Cli::try_parse_from(["nox", "mic"]).is_err());
    }

    #[test]
    fn dns_commands() {
        for (args, want) in [
            (&["nox", "dns"][..], "status"),
            (&["nox", "dns", "native"][..], "native"),
            (&["nox", "dns", "default"][..], "default"),
        ] {
            let cli = Cli::try_parse_from(args).unwrap();
            let Some(Cmd::Dns { action }) = cli.command else {
                panic!("not dns")
            };
            let got = match action {
                None => "status",
                Some(DnsCmd::Native) => "native",
                Some(DnsCmd::Default) => "default",
            };
            assert_eq!(got, want);
        }
        assert!(Cli::try_parse_from(["nox", "dns", "cloud"]).is_err());
    }

    #[test]
    fn lab_commands() {
        let cli = Cli::try_parse_from(["nox", "lab", "attach", "coding"]).unwrap();
        let Some(Cmd::Lab {
            action: Lab::Attach { vm },
        }) = cli.command
        else {
            panic!("not lab attach")
        };
        assert_eq!(vm, "coding");
        assert!(matches!(
            Cli::try_parse_from(["nox", "lab", "status"])
                .unwrap()
                .command,
            Some(Cmd::Lab { action: Lab::List })
        ));
        assert!(Cli::try_parse_from(["nox", "lab", "attach"]).is_err());
    }

    #[test]
    fn term_filter_drop_timing() {
        let parse = |a: &[&str]| match Cli::try_parse_from(a).unwrap().command {
            Some(Cmd::TermFilter { drop_timing }) => drop_timing,
            _ => panic!("not term-filter"),
        };
        assert!(!parse(&["nox", "term-filter"]));
        assert!(parse(&["nox", "term-filter", "--drop-timing"]));
    }

    #[test]
    fn rebuild_iso() {
        let cli =
            Cli::try_parse_from(["nox", "rebuild", "--iso", "disp", "--branch", "b"]).unwrap();
        let Some(Cmd::Rebuild {
            switch,
            iso,
            machine,
            branch,
            ..
        }) = cli.command
        else {
            panic!("not rebuild")
        };
        assert_eq!(
            build_args(switch, iso, machine, branch),
            ["--iso", "disp", "--branch", "b"]
        );
        assert!(Cli::try_parse_from(["nox", "rebuild", "--iso", "disp", "--switch"]).is_err());
        assert!(Cli::try_parse_from(["nox", "update", "--iso", "disp"]).is_err());
    }

    #[test]
    fn rebuild_all() {
        let cli =
            Cli::try_parse_from(["nox", "rebuild", "--all", "--switch", "--branch", "b"]).unwrap();
        let Some(Cmd::Rebuild {
            all,
            switch,
            iso,
            machine,
            branch,
            ..
        }) = cli.command
        else {
            panic!("not rebuild")
        };
        // update-all without --bump: dom0 as the branch is, then the images
        assert_eq!(build_program(all), "update-all");
        assert_eq!(
            build_args(switch, iso, machine, branch),
            ["--switch", "--branch", "b"]
        );
        assert_eq!(build_program(false), "dom0-update");
        assert!(Cli::try_parse_from(["nox", "rebuild", "--all", "--iso", "disp"]).is_err());
    }

    #[test]
    fn update_bumps() {
        let cli = Cli::try_parse_from(["nox", "update", "--all", "--switch"]).unwrap();
        let Some(Cmd::Update {
            all,
            switch,
            machine,
            branch,
            ..
        }) = cli.command
        else {
            panic!("not update")
        };
        assert!(all);
        assert_eq!(build_args(switch, None, machine, branch), ["--switch"]);
    }

    #[test]
    fn yes_needs_all() {
        for cmd in ["update", "rebuild"] {
            let cli = Cli::try_parse_from(["nox", cmd, "--all", "-y"]).unwrap();
            let yes = match cli.command {
                Some(Cmd::Update { yes, .. } | Cmd::Rebuild { yes, .. }) => yes,
                _ => panic!("not {cmd}"),
            };
            assert!(yes);
            assert_eq!(yes_arg(yes), Some("--yes".into()));
            assert!(Cli::try_parse_from(["nox", cmd, "--all", "--yes"]).is_ok());
            assert!(Cli::try_parse_from(["nox", cmd, "--yes"]).is_err());
        }
        assert_eq!(yes_arg(false), None);
    }

    #[test]
    fn update_builders() {
        let cli = Cli::try_parse_from([
            "nox",
            "update",
            "--parallel",
            "2",
            "--max-jobs",
            "4",
            "--cores",
            "0",
            "--builder",
            "desktop",
            "--builder",
            "builder-dev",
        ])
        .unwrap();
        let Some(Cmd::Update { builders, .. }) = cli.command else {
            panic!("not update")
        };
        assert_eq!(
            builders.args(),
            [
                "--parallel",
                "2",
                "--max-jobs",
                "4",
                "--cores",
                "0",
                "--builder",
                "desktop",
                "--builder",
                "builder-dev"
            ]
        );
        assert!(Cli::try_parse_from(["nox", "update", "--parallel", "0"]).is_err());
        assert!(Cli::try_parse_from(["nox", "rebuild", "--max-jobs", "0"]).is_err());
    }

    #[test]
    fn builder_names_checked() {
        let cli = Cli::try_parse_from([
            "nox",
            "update",
            "--builder",
            "desktop",
            "--builder",
            "builder-dev",
        ])
        .unwrap();
        let Some(Cmd::Update { builders, .. }) = cli.command else {
            panic!("not update")
        };
        let known = vec!["builder-desktop".to_string(), "builder-dev".to_string()];
        assert!(builders.check(&known).is_ok());
        assert!(builders
            .check(&known[..1])
            .unwrap_err()
            .contains("builder-dev"));
        assert!(builders
            .check(&[])
            .unwrap_err()
            .contains("no group builders"));
    }

    #[test]
    fn run_keeps_program_flags() {
        let cli = Cli::try_parse_from(["nox", "run", "coding", "foot", "-e", "htop"]).unwrap();
        let Some(Cmd::Run { vm, cmd }) = cli.command else {
            panic!("not run")
        };
        assert_eq!(vm, "coding");
        assert_eq!(cmd, ["foot", "-e", "htop"]);
    }

    #[test]
    fn restart_names_and_filters() {
        let cli = Cli::try_parse_from(["nox", "restart", "--stale", "chat", "irc"]).unwrap();
        let Some(Cmd::Restart { sel, fresh }) = cli.command else {
            panic!("not restart")
        };
        assert_eq!(sel.vms, ["chat", "irc"]);
        assert!(sel.filter.stale && !sel.filter.running && sel.filter.group.is_none());
        assert!(!fresh.fresh);
    }

    #[test]
    fn restart_fresh_and_disp() {
        let cli = Cli::try_parse_from(["nox", "restart", "--fresh", "sys-net"]).unwrap();
        let Some(Cmd::Restart { sel, fresh }) = cli.command else {
            panic!("not restart")
        };
        assert_eq!(sel.vms, ["sys-net"]);
        assert!(fresh.fresh);
        let cli = Cli::try_parse_from(["nox", "disp", "firefox", "--private-window"]).unwrap();
        let Some(Cmd::Disp { from, cmd }) = cli.command else {
            panic!("not disp")
        };
        assert_eq!(cmd, ["firefox", "--private-window"]);
        assert_eq!(from, None);
        let cli = Cli::try_parse_from(["nox", "disp", "--from", "b", "firefox"]).unwrap();
        let Some(Cmd::Disp { from, cmd }) = cli.command else {
            panic!("not disp")
        };
        assert_eq!(from.as_deref(), Some("b"));
        assert_eq!(cmd, ["firefox"]);
        assert!(Cli::try_parse_from(["nox", "stop", "--fresh", "x"]).is_err());
    }

    #[test]
    fn entries_by_group() {
        let text = "## xen\nsudo xl list # Domains\n\n# a comment\nsudo xl console <vm>-vm\n\
                    ## nix\nnix eval \"nixpkgs#hello.version\" # Version of a package\n\
                    ## xen\nsudo xl dmesg # appended later\n";
        let xen = entries(text, "xen");
        assert_eq!(
            xen,
            [
                Entry {
                    cmd: "sudo xl list".into(),
                    desc: "Domains".into()
                },
                Entry {
                    cmd: "sudo xl console <vm>-vm".into(),
                    desc: "".into()
                },
                Entry {
                    cmd: "sudo xl dmesg".into(),
                    desc: "appended later".into()
                },
            ]
        );
        let nix = entries(text, "nix");
        assert_eq!(nix[0].cmd, "nix eval \"nixpkgs#hello.version\"");
        assert_eq!(nix[0].desc, "Version of a package");
        assert!(entries(text, "root").is_empty());
    }

    fn backup(args: &[&str]) -> Result<backup::Req, clap::Error> {
        let mut v = vec!["nox", "backup"];
        v.extend(args);
        let cli = Cli::try_parse_from(v)?;
        let Some(Cmd::Backup(b)) = cli.command else {
            panic!("not backup")
        };
        Ok(backup_req(b))
    }

    #[test]
    fn backup_targets() {
        use backup::{Req, Sel};
        let names = |v: &[&str]| Sel::Names(v.iter().map(|s| s.to_string()).collect());
        assert_eq!(
            backup(&["coding:home,var", "chat"]).unwrap(),
            Req::Backup {
                sel: names(&["coding:home,var", "chat"]),
                level: 3
            }
        );
        assert_eq!(
            backup(&["--all"]).unwrap(),
            Req::Backup {
                sel: Sel::All,
                level: 3
            }
        );
        assert_eq!(
            backup(&["coding", "--level", "9"]).unwrap(),
            Req::Backup {
                sel: names(&["coding"]),
                level: 9
            }
        );
        assert!(backup(&[]).is_err());
        assert!(backup(&["--all", "chat"]).is_err());
        assert!(backup(&["--level", "20", "coding"]).is_err());
        // the home mode is gone
        assert!(backup(&["--full", "coding"]).is_err());
    }

    #[test]
    fn backup_subcommands() {
        use backup::{Req, Sel};
        let names = |v: &[&str]| Sel::Names(v.iter().map(|s| s.to_string()).collect());
        assert_eq!(
            backup(&["restore", "--from", "2026-10-21_201500", "chat"]).unwrap(),
            Req::Restore {
                from: Some("2026-10-21_201500".into()),
                sel: names(&["chat"])
            }
        );
        assert_eq!(
            backup(&["restore", "--all"]).unwrap(),
            Req::Restore {
                from: None,
                sel: Sel::All
            }
        );
        assert!(backup(&["restore", "--from", "yesterday", "chat"]).is_err());
        assert!(backup(&["restore"]).is_err());
        assert!(backup(&["restore", "--full", "coding"]).is_err());
        assert_eq!(backup(&["disks", "--all"]).unwrap(), Req::Disks(Sel::All));
        assert_eq!(backup(&["list"]).unwrap(), Req::List);
        assert_eq!(backup(&["close"]).unwrap(), Req::Close);
        assert_eq!(
            backup(&["prune", "--keep", "5", "-n", "chat"]).unwrap(),
            Req::Prune {
                keep: 5,
                dry_run: true,
                targets: vec!["chat".into()]
            }
        );
        // --keep 0: everything goes (asks first)
        assert!(backup(&["prune", "--keep", "0"]).is_ok());
        assert!(backup(&["prune", "chat"]).is_err());
        assert!(backup(&["list", "chat"]).is_err());
    }

    #[test]
    fn help_as_last_word() {
        let os = |v: &[&str]| v.iter().map(OsString::from).collect::<Vec<_>>();
        assert_eq!(
            help_word(os(&["nox", "backup", "restore", "help"])),
            os(&["nox", "backup", "restore", "--help"])
        );
        assert_eq!(
            help_word(os(&["nox", "backup", "help"])),
            os(&["nox", "backup", "--help"])
        );
        assert_eq!(
            help_word(os(&["nox", "ls", "help"])),
            os(&["nox", "ls", "--help"])
        );
        // only directly after subcommand names, and only as the last word
        assert_eq!(help_word(os(&["nox", "help"])), os(&["nox", "help"]));
        assert_eq!(
            help_word(os(&["nox", "run", "coding", "help"])),
            os(&["nox", "run", "coding", "help"])
        );
        assert_eq!(
            help_word(os(&["nox", "backup", "help", "restore"])),
            os(&["nox", "backup", "help", "restore"])
        );
    }
}
