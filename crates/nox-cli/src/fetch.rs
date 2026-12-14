//! `nox fetch`: the system at a glance, like fastfetch: a NoX logo next to
//! the machine, the system, the hardware and the domains. Only reads and
//! never asks: a value this machine does not give (no DMI, no sudo rule for
//! `xl info`, no lspci) is left out.

use std::collections::BTreeSet;
use std::fs;
use std::io::IsTerminal;
use std::path::Path;
use std::process::ExitCode;

use nox_api::fetch::{Disk, Fetch, Hardware, Machine, System, Vms};
use nox_api::vm::{ImageState, VmList, VmState};
use serde::Deserialize;

use crate::{manage, out, registry, sys};

const LOGO: [&str; 5] = [
    r" _   _       __  __",
    r"| \ | | ___  \ \/ /",
    r"|  \| |/ _ \  \  / ",
    r"| |\  | (_) | /  \ ",
    r"|_| \_|\___/ /_/\_\",
];

/// Registry section `fetch` (nixos/lib/systems.nix)
#[derive(Deserialize, Default)]
struct Section {
    #[serde(default)]
    nox: Option<String>,
}

/// A file's text, trimmed; None if missing, unreadable or empty
fn read(path: impl AsRef<Path>) -> Option<String> {
    let s = fs::read_to_string(path).ok()?;
    let s = s.trim();
    (!s.is_empty()).then(|| s.to_string())
}

/// What firmware writes where it has nothing to say
fn dmi_value(s: Option<String>) -> Option<String> {
    let s = s?;
    let l = s.to_ascii_lowercase();
    let filler = [
        "to be filled by o.e.m.",
        "default string",
        "system product name",
        "system manufacturer",
        "not specified",
        "not applicable",
        "none",
        "0123456789",
        "123456789",
    ];
    (!filler.contains(&l.as_str()) && !s.chars().all(|c| c == '0' || c == ' ')).then_some(s)
}

fn machine() -> Machine {
    let dmi = |f: &str| dmi_value(read(format!("/sys/class/dmi/id/{f}")));
    let bios = match (dmi("bios_version"), dmi("bios_date")) {
        (Some(v), Some(d)) => Some(format!("{v} ({d})")),
        (v, d) => v.or(d),
    };
    Machine {
        vendor: dmi("sys_vendor"),
        model: dmi("product_name"),
        version: dmi("product_version"),
        serial: dmi("product_serial"),
        bios,
    }
}

/// `key : value` lines of `xl info`
fn xl_field<'a>(info: &'a str, key: &str) -> Option<&'a str> {
    info.lines().find_map(|l| {
        let (k, v) = l.split_once(':')?;
        (k.trim() == key).then(|| v.trim())
    })
}

/// The generation number of a profile link name (`system-812-link`)
fn generation(link: &str) -> Option<u32> {
    link.strip_prefix("system-")?
        .strip_suffix("-link")?
        .parse()
        .ok()
}

/// The generation whose system is `system` (/run/booted-system)
fn generation_of(profiles: &str, system: &str) -> Option<u32> {
    let want = fs::canonicalize(system).ok()?;
    fs::read_dir(profiles).ok()?.flatten().find_map(|e| {
        let n = generation(&e.file_name().to_string_lossy())?;
        (fs::canonicalize(e.path()).ok()? == want).then_some(n)
    })
}

fn same(a: &str, b: &str) -> bool {
    match (fs::canonicalize(a), fs::canonicalize(b)) {
        (Ok(a), Ok(b)) => a == b,
        _ => true,
    }
}

fn system(xl: Option<&str>) -> System {
    const PROFILE: &str = "/nix/var/nix/profiles/system";
    let version = |args: &[&str]| {
        sys::output("nixos-version", args)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    };
    let nixpkgs_rev = version(&["--json"]).and_then(|j| {
        serde_json::from_str::<serde_json::Value>(&j)
            .ok()?
            .get("nixpkgsRevision")?
            .as_str()
            .map(String::from)
    });
    // From /sys without sudo: major, minor, extra (".0")
    let xen = xl
        .and_then(|i| xl_field(i, "xen_version").map(String::from))
        .or_else(|| {
            let v = |f: &str| read(format!("/sys/hypervisor/version/{f}"));
            Some(format!(
                "{}.{}{}",
                v("major")?,
                v("minor")?,
                v("extra").unwrap_or_default()
            ))
        });
    System {
        nixos: version(&[]),
        kernel: read("/proc/sys/kernel/osrelease"),
        xen,
        generation: fs::read_link(PROFILE)
            .ok()
            .and_then(|l| generation(&l.to_string_lossy())),
        booted_generation: generation_of("/nix/var/nix/profiles", "/run/booted-system"),
        test: !same("/run/current-system", PROFILE),
        reboot_pending: !same("/run/booted-system", PROFILE),
        // Exit 1 and nothing on stdout when unknown
        config_rev: version(&["--configuration-revision"]),
        nox_rev: registry::section::<Section>("fetch")
            .ok()
            .and_then(|s| s.nox),
        nixpkgs_rev,
        uptime_secs: read("/proc/uptime").and_then(|u| u.split('.').next()?.parse().ok()),
    }
}

/// The quoted fields of one `lspci -mm` line
fn quoted(line: &str) -> Vec<&str> {
    line.split('"').skip(1).step_by(2).collect()
}

/// "Advanced Micro Devices, Inc. [AMD/ATI]" -> "AMD/ATI"
fn vendor(v: &str) -> &str {
    match (v.find('['), v.rfind(']')) {
        (Some(a), Some(b)) if a < b => &v[a + 1..b],
        _ => v
            .trim_end_matches(", Inc.")
            .trim_end_matches(" Corporation")
            .trim_end_matches(" Corp."),
    }
}

/// Display controllers of `lspci -mm`
fn gpus(lspci: &str) -> Vec<String> {
    lspci
        .lines()
        .filter_map(|l| {
            let f = quoted(l);
            let (class, ven, dev) = (f.first()?, f.get(1)?, f.get(2)?);
            [
                "VGA compatible controller",
                "3D controller",
                "Display controller",
            ]
            .contains(class)
            .then(|| format!("{} {dev}", vendor(ven)))
        })
        .collect()
}

/// `df -B1 --output=size,used,avail /`
fn disk(df: &str) -> Option<Disk> {
    let n: Vec<u64> = df
        .lines()
        .nth(1)?
        .split_whitespace()
        .filter_map(|w| w.parse().ok())
        .collect();
    match n[..] {
        [total, used, free] => Some(Disk {
            total_bytes: total,
            used_bytes: used,
            free_bytes: free,
        }),
        _ => None,
    }
}

/// A `/proc/meminfo` value in MiB
fn meminfo_mib(meminfo: &str, key: &str) -> Option<u64> {
    let kb: u64 = meminfo
        .lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix(':'))?
        .split_whitespace()
        .next()?
        .parse()
        .ok()?;
    Some(kb / 1024)
}

fn hardware(xl: Option<&str>) -> Hardware {
    let cpuinfo = read("/proc/cpuinfo").unwrap_or_default();
    let num = |k: &str| xl.and_then(|i| xl_field(i, k)?.parse::<u64>().ok());
    Hardware {
        cpu: cpuinfo.lines().find_map(|l| {
            let (k, v) = l.split_once(':')?;
            (k.trim() == "model name").then(|| v.trim().to_string())
        }),
        threads: num("nr_cpus").map(|n| n as u32),
        dom0_vcpus: Some(
            cpuinfo
                .lines()
                .filter(|l| l.starts_with("processor"))
                .count() as u32,
        )
        .filter(|&n| n > 0),
        memory_mib: num("total_memory"),
        memory_free_mib: num("free_memory"),
        dom0_memory_mib: read("/proc/meminfo").and_then(|m| meminfo_mib(&m, "MemTotal")),
        gpus: sys::output("lspci", ["-mm"])
            .map(|o| gpus(&o))
            .unwrap_or_default(),
        disk: sys::output("df", ["-B1", "--output=size,used,avail", "/"]).and_then(|o| disk(&o)),
    }
}

/// The domains this machine has (a registry VM of another host is unknown)
fn vms(list: &VmList) -> Vms {
    let here: Vec<_> = list
        .vms
        .iter()
        .filter(|v| v.state != VmState::Unknown)
        .collect();
    let count = |f: fn(&nox_api::vm::VmStatus) -> bool| here.iter().filter(|v| f(v)).count() as u32;
    Vms {
        total: here.len() as u32,
        running: count(|v| matches!(v.state, VmState::Running | VmState::Starting)),
        stale: count(|v| v.image == ImageState::Stale),
        image_domains: count(|v| v.image_domain),
        groups: here
            .iter()
            .filter_map(|v| v.group.clone())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect(),
    }
}

fn collect() -> Fetch {
    // Level 1 of dom0/tools/privileges.nix; without the rule: no password
    // prompt (-n), the values from /sys and /proc only
    let xl = sys::output("sudo", ["-n", "xl", "info"]).filter(|s| !s.trim().is_empty());
    let list = manage::list_data(&manage::Sel::default()).unwrap_or(VmList { vms: Vec::new() });
    Fetch {
        user: std::env::var("USER").unwrap_or_default(),
        host: read("/proc/sys/kernel/hostname").unwrap_or_default(),
        machine: machine(),
        system: system(xl.as_deref()),
        hardware: hardware(xl.as_deref()),
        vms: vms(&list),
    }
}

fn gib(mib: u64) -> String {
    format!("{:.1} GiB", mib as f64 / 1024.0)
}

fn short(rev: &str) -> String {
    match rev.strip_suffix("-dirty") {
        Some(r) => format!("{} (dirty)", &r[..r.len().min(7)]),
        None => rev[..rev.len().min(7)].to_string(),
    }
}

fn uptime(secs: u64) -> String {
    let (d, h, m) = (secs / 86400, secs / 3600 % 24, secs / 60 % 60);
    match (d, h) {
        (0, 0) => format!("{m} min"),
        (0, _) => format!("{h} h {m} min"),
        _ => format!("{d} d {h} h {m} min"),
    }
}

/// The value lines (key, value), only what is known
fn lines(f: &Fetch) -> Vec<(&'static str, String)> {
    let mut l: Vec<(&str, String)> = Vec::new();
    let m = &f.machine;
    // "HP" + "HP Laptop 15s": the vendor once
    let vendor = m
        .vendor
        .as_deref()
        .filter(|v| !m.model.as_deref().is_some_and(|p| p.starts_with(v)));
    let model = [vendor, m.model.as_deref(), m.version.as_deref()]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join(" ");
    if !model.is_empty() {
        l.push(("Machine", model));
    }
    if let Some(s) = &m.serial {
        l.push(("Serial", s.clone()));
    }
    if let Some(b) = &m.bios {
        l.push(("BIOS", b.clone()));
    }
    let s = &f.system;
    if let Some(v) = &s.nixos {
        l.push(("OS", format!("NixOS {v}")));
    }
    if let Some(k) = &s.kernel {
        l.push(("Kernel", k.clone()));
    }
    if let Some(x) = &s.xen {
        l.push(("Xen", x.clone()));
    }
    let mut gen = s
        .generation
        .map(|g| g.to_string())
        .unwrap_or_else(|| "?".into());
    if s.test {
        gen.push_str(", running a test activation");
    }
    if s.reboot_pending {
        match s.booted_generation {
            Some(b) => gen.push_str(&format!(", booted {b} (reboot pending)")),
            None => gen.push_str(", reboot pending"),
        }
    }
    l.push(("Generation", gen));
    let revs = [
        s.config_rev
            .as_deref()
            .map(|r| format!("config {}", short(r))),
        s.nox_rev.as_deref().map(|r| format!("NoX {}", short(r))),
        s.nixpkgs_rev
            .as_deref()
            .map(|r| format!("nixpkgs {}", short(r))),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>();
    if !revs.is_empty() {
        l.push(("Revisions", revs.join(", ")));
    }
    if let Some(u) = s.uptime_secs {
        l.push(("Uptime", uptime(u)));
    }
    let h = &f.hardware;
    let threads = [
        h.threads.map(|t| format!("{t} threads")),
        h.dom0_vcpus.map(|v| format!("dom0 {v} vCPUs")),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>()
    .join(", ");
    match (&h.cpu, threads.is_empty()) {
        (Some(c), false) => l.push(("CPU", format!("{c} ({threads})"))),
        (Some(c), true) => l.push(("CPU", c.clone())),
        (None, false) => l.push(("CPU", threads)),
        (None, true) => {}
    }
    for g in &h.gpus {
        l.push(("GPU", g.clone()));
    }
    let mem = [
        h.memory_mib.map(gib),
        h.memory_free_mib.map(|f| format!("{} free", gib(f))),
        h.dom0_memory_mib.map(|d| format!("dom0 {}", gib(d))),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>();
    if !mem.is_empty() {
        l.push(("Memory", mem.join(", ")));
    }
    if let Some(d) = &h.disk {
        let g = |b: u64| b / (1 << 30);
        let pct = (d.used_bytes * 100).checked_div(d.total_bytes).unwrap_or(0);
        l.push((
            "Disk (/)",
            format!(
                "{} / {} GiB ({pct} %), {} GiB free",
                g(d.used_bytes),
                g(d.total_bytes),
                g(d.free_bytes)
            ),
        ));
    }
    let v = &f.vms;
    let mut doms = format!("{} running of {}", v.running, v.total);
    if v.stale > 0 {
        doms.push_str(&format!(", {} stale", v.stale));
    }
    if v.image_domains > 0 {
        doms.push_str(&format!(", {} image domains", v.image_domains));
    }
    l.push(("VMs", doms));
    if !v.groups.is_empty() {
        l.push(("Store groups", v.groups.join(", ")));
    }
    l
}

/// Logo left, title and values right; colors only on a terminal without
/// NO_COLOR
fn text(f: &Fetch, color: bool) -> Vec<String> {
    let paint = |code: &str, s: &str| {
        if color {
            format!("\x1b[{code}m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    };
    let title = format!("{}@{}", f.user, f.host);
    let mut right = vec![paint("1", &title), "-".repeat(title.chars().count())];
    let vals = lines(f);
    let width = vals.iter().map(|(k, _)| k.len()).max().unwrap_or(0);
    right.extend(
        vals.iter()
            .map(|(k, v)| format!("{}  {v}", paint("1;36", &format!("{k:width$}")))),
    );
    let logo_w = LOGO.iter().map(|l| l.chars().count()).max().unwrap_or(0);
    (0..right.len().max(LOGO.len()))
        .map(|i| {
            let logo = LOGO.get(i).copied().unwrap_or("");
            let r = right.get(i).map(String::as_str).unwrap_or("");
            let pad = " ".repeat(logo_w - logo.chars().count());
            format!("{}{pad}   {r}", paint("1;36", logo))
                .trim_end()
                .to_string()
        })
        .collect()
}

pub fn main() -> ExitCode {
    let f = collect();
    let color = std::io::stdout().is_terminal() && std::env::var_os("NO_COLOR").is_none();
    out::finish("fetch", out::Outcome::ok(f), |f| {
        for line in text(f, color) {
            println!("{line}");
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xl_info_fields() {
        let i = "host                   : hp\nnr_cpus                : 12\ntotal_memory           : 32078\nxen_version            : 4.22.0\n";
        assert_eq!(xl_field(i, "nr_cpus"), Some("12"));
        assert_eq!(xl_field(i, "xen_version"), Some("4.22.0"));
        assert_eq!(xl_field(i, "free_memory"), None);
    }

    #[test]
    fn generations_and_revs() {
        assert_eq!(generation("system-812-link"), Some(812));
        assert_eq!(generation("foo"), None);
        assert_eq!(
            short("1123194abb68982da69dd8fca049acb9d3ad0dd8-dirty"),
            "1123194 (dirty)"
        );
        assert_eq!(short("08daf4c0123"), "08daf4c");
        assert_eq!(uptime(9 * 86400 + 7 * 3600 + 3 * 60), "9 d 7 h 3 min");
        assert_eq!(uptime(59 * 60), "59 min");
    }

    #[test]
    fn lspci_df_meminfo() {
        let l = "03:00.0 \"VGA compatible controller\" \"Advanced Micro Devices, Inc. [AMD/ATI]\" \"Lucienne\" -rc2 -p00 \"Hewlett-Packard Company\" \"Device 887a\"\n\
                 01:00.0 \"3D controller\" \"NVIDIA Corporation\" \"GA107M [GeForce RTX 3050 Mobile]\" -ra1 \"Xyz\" \"Device\"\n\
                 00:14.0 \"USB controller\" \"Intel Corporation\" \"Foo\" \"\" \"\"";
        assert_eq!(
            gpus(l),
            [
                "AMD/ATI Lucienne",
                "NVIDIA GA107M [GeForce RTX 3050 Mobile]"
            ]
        );
        let d = disk(
            "   1B-blocks         Used        Avail\n466175766528 324696412160 117723684864\n",
        )
        .unwrap();
        assert_eq!((d.total_bytes, d.free_bytes), (466175766528, 117723684864));
        assert_eq!(disk("garbage"), None);
        assert_eq!(
            meminfo_mib("MemTotal:       12582912 kB\nMemFree: 1 kB\n", "MemTotal"),
            Some(12288)
        );
    }

    #[test]
    fn dmi_filler_is_dropped() {
        assert_eq!(dmi_value(Some("To be filled by O.E.M.".into())), None);
        assert_eq!(dmi_value(Some("000000".into())), None);
        assert_eq!(dmi_value(Some("HP".into())).as_deref(), Some("HP"));
    }

    #[test]
    fn text_without_color_and_unknown_values() {
        let f = Fetch {
            user: "nx".into(),
            host: "hp".into(),
            ..Fetch::default()
        };
        let t = text(&f, false);
        assert!(t[0].starts_with(LOGO[0]) && t[0].ends_with("nx@hp"));
        assert!(t.iter().any(|l| l.contains("Generation  ?")));
        assert!(t.iter().any(|l| l.contains("VMs         0 running of 0")));
        assert!(t.iter().all(|l| !l.contains('\x1b')));
    }
}
