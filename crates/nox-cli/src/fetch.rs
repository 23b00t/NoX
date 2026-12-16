//! `nox fetch`: the system at a glance, like fastfetch: a NoX logo next to
//! the machine, the firmware, the system, the hardware and the domains. Only
//! reads and never asks: a value this machine does not give (no DMI, no sudo
//! rule for `xl info`, no lspci) is left out. Devices passed through to a VM
//! are shown as dom0 sees them (held by pciback, the module the VM loads);
//! their firmware is only known inside the VM. `--share` leaves out what
//! identifies the machine or its owner, for bug reports.
//!
//! Fast on purpose: the few programs run in parallel, the rest are files in
//! /sys and /proc; nothing per VM (no `nix-store`, no `xl` per domain).

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::IsTerminal;
use std::path::Path;
use std::process::ExitCode;
use std::thread;

use nox_api::fetch::{
    Battery, Device, DeviceClass, Disk, Drive, Fetch, Hardware, Machine, Platform, System,
    UsbDevice, UsbInventory, Vms,
};
use serde::Deserialize;

use crate::{out, registry, sys};

const LOGO: [&str; 5] = [
    r" _   _       __  __",
    r"| \ | | ___  \ \/ /",
    r"|  \| |/ _ \  \  / ",
    r"| |\  | (_) | /  \ ",
    r"|_| \_|\___/ /_/\_\",
];

/// Where the runners of this machine's VMs live
const MICROVMS: &str = "/var/lib/microvms";

/// Registry section `fetch` (nixos/lib/systems.nix)
#[derive(Deserialize, Default)]
struct Section {
    #[serde(default)]
    nox: Option<String>,
}

/// Registry section `usb`: only the inventory
#[derive(Deserialize, Default)]
struct UsbSection {
    #[serde(default)]
    devices: Vec<UsbPolicy>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UsbPolicy {
    id: String,
    name: String,
    #[serde(default)]
    default_owner: Option<String>,
}

/// A file's text, trimmed; None if missing, unreadable or empty
fn read(path: impl AsRef<Path>) -> Option<String> {
    let s = fs::read_to_string(path).ok()?;
    let s = s.trim();
    (!s.is_empty()).then(|| s.to_string())
}

fn read_num<T: std::str::FromStr>(path: impl AsRef<Path>) -> Option<T> {
    read(path)?.parse().ok()
}

/// The last part of a symlink's target (a driver, a PCI slot)
fn link_name(path: impl AsRef<Path>) -> Option<String> {
    let t = fs::read_link(path).ok()?;
    Some(t.file_name()?.to_string_lossy().into_owned())
}

/// The names in a directory, sorted (empty if it does not exist)
fn dir_names(path: impl AsRef<Path>) -> Vec<String> {
    let mut v: Vec<String> = fs::read_dir(path)
        .map(|d| {
            d.flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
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
        "serialnumber",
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

/// A `key : value` field of /proc/cpuinfo (the first CPU)
fn cpuinfo_field(cpuinfo: &str, key: &str) -> Option<String> {
    cpuinfo.lines().find_map(|l| {
        let (k, v) = l.split_once(':')?;
        (k.trim() == key).then(|| v.trim().to_string())
    })
}

/// The Secure Boot EFI variable: 4 bytes of attributes, then 0 or 1
fn secure_boot(var: &[u8]) -> Option<bool> {
    (var.len() == 5).then(|| var[4] == 1)
}

fn platform(xl: Option<&str>, cpuinfo: &str) -> Platform {
    let efi = Path::new("/sys/firmware/efi").exists();
    let sb = dir_names("/sys/firmware/efi/efivars")
        .into_iter()
        .find(|n| n.starts_with("SecureBoot-"))
        .and_then(|n| fs::read(format!("/sys/firmware/efi/efivars/{n}")).ok())
        .and_then(|v| secure_boot(&v));
    let tpm = read("/sys/class/tpm/tpm0/tpm_version_major").map(|m| match m.as_str() {
        "1" => "1.2".to_string(),
        m => format!("{m}.0"),
    });
    let iommu_kind = match cpuinfo_field(cpuinfo, "vendor_id").as_deref() {
        Some("AuthenticAMD") => Some("AMD-Vi".to_string()),
        Some("GenuineIntel") => Some("VT-d".to_string()),
        _ => None,
    };
    Platform {
        boot: Some(if efi { "UEFI" } else { "BIOS" }.to_string()),
        secure_boot: sb,
        tpm,
        iommu: xl
            .and_then(|i| xl_field(i, "virt_caps"))
            .map(|c| c.split_whitespace().any(|w| w == "hvm_directio")),
        iommu_kind,
        microcode: cpuinfo_field(cpuinfo, "microcode"),
    }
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

/// `nixos-version` output, trimmed
fn version_text(s: Option<String>) -> Option<String> {
    s.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn system(
    xl: Option<&str>,
    nixos: Option<String>,
    json: Option<String>,
    rev: Option<String>,
) -> System {
    const PROFILE: &str = "/nix/var/nix/profiles/system";
    let nixpkgs_rev = json.and_then(|j| {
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
        nixos: version_text(nixos),
        kernel: read("/proc/sys/kernel/osrelease"),
        xen,
        generation: fs::read_link(PROFILE)
            .ok()
            .and_then(|l| generation(&l.to_string_lossy())),
        booted_generation: generation_of("/nix/var/nix/profiles", "/run/booted-system"),
        test: !same("/run/current-system", PROFILE),
        reboot_pending: !same("/run/booted-system", PROFILE),
        // Exit 1 and nothing on stdout when unknown
        config_rev: version_text(rev),
        nox_rev: registry::section::<Section>("fetch")
            .ok()
            .and_then(|s| s.nox),
        nixpkgs_rev,
        uptime_secs: read("/proc/uptime").and_then(|u| u.split('.').next()?.parse().ok()),
    }
}

/// "Advanced Micro Devices, Inc. [AMD/ATI]" -> "AMD/ATI",
/// "Realtek Semiconductor Co., Ltd." -> "Realtek"
fn vendor(v: &str) -> &str {
    if let (Some(a), Some(b)) = (v.find('['), v.rfind(']')) {
        if a < b {
            return &v[a + 1..b];
        }
    }
    const SUFFIXES: [&str; 9] = [
        ".",
        ",",
        " Inc",
        " Ltd",
        " Co",
        " Corporation",
        " Corp",
        " Semiconductor",
        " Technology",
    ];
    let mut v = v.trim();
    while let Some(s) = SUFFIXES.iter().find_map(|s| v.strip_suffix(s)) {
        v = s.trim_end();
    }
    v
}

fn device_class(kind: &str) -> DeviceClass {
    match kind {
        "VGA compatible controller" | "3D controller" | "Display controller" => DeviceClass::Gpu,
        "Network controller" | "Ethernet controller" => DeviceClass::Network,
        "Non-Volatile memory controller"
        | "SATA controller"
        | "RAID bus controller"
        | "SCSI storage controller"
        | "Mass storage controller" => DeviceClass::Storage,
        "Audio device" | "Multimedia controller" | "Multimedia audio controller" => {
            DeviceClass::Audio
        }
        "USB controller" => DeviceClass::Usb,
        _ => DeviceClass::Other,
    }
}

/// The devices of `lspci -vmm -k -D` worth showing: the classes above and
/// whatever is held for passthrough
fn pci_devices(lspci: &str) -> Vec<Device> {
    lspci
        .split("\n\n")
        .filter_map(|block| {
            let mut d = Device::default();
            for line in block.lines() {
                let Some((k, v)) = line.split_once(":\t") else {
                    continue;
                };
                match k {
                    "Slot" => d.slot = v.to_string(),
                    "Class" => d.kind = v.to_string(),
                    "Vendor" => d.vendor = vendor(v).to_string(),
                    "Device" => d.name = v.to_string(),
                    "Driver" => d.driver = Some(v.to_string()),
                    "Module" => d.modules.push(v.to_string()),
                    _ => {}
                }
            }
            d.class = device_class(&d.kind);
            let keep = d.class != DeviceClass::Other || d.driver.as_deref() == Some("pciback");
            (!d.slot.is_empty() && keep).then_some(d)
        })
        .collect()
}

/// "01:00.0" -> "0000:01:00.0"
fn full_slot(s: &str) -> String {
    if s.matches(':').count() == 1 {
        format!("0000:{s}")
    } else {
        s.to_string()
    }
}

/// PCI slot -> the VMs (of this system: old state dirs stay) whose runner
/// passes it through
fn passthrough(names: &[String]) -> BTreeMap<String, Vec<String>> {
    let mut map: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for vm in names {
        let Some(list) = read(format!("{MICROVMS}/{vm}/current/share/microvm/pci-devices")) else {
            continue;
        };
        for slot in list.split_whitespace() {
            map.entry(full_slot(slot)).or_default().push(vm.clone());
        }
    }
    map
}

/// The first line `Codec: …` of /proc/asound/cardN/codec#M
fn codec_name(text: &str) -> Option<String> {
    text.lines()
        .find_map(|l| l.strip_prefix("Codec: "))
        .map(|s| s.trim().to_string())
}

/// PCI slot -> HDA codecs on it
fn audio_codecs() -> BTreeMap<String, Vec<String>> {
    let mut map: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for card in dir_names("/proc/asound").into_iter().filter(|c| {
        c.strip_prefix("card")
            .is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
    }) {
        let Some(slot) = link_name(format!("/sys/class/sound/{card}/device")) else {
            continue;
        };
        for f in dir_names(format!("/proc/asound/{card}"))
            .into_iter()
            .filter(|f| f.starts_with("codec#"))
        {
            if let Some(c) = fs::read_to_string(format!("/proc/asound/{card}/{f}"))
                .ok()
                .and_then(|t| codec_name(&t))
            {
                map.entry(slot.clone()).or_default().push(c);
            }
        }
    }
    map
}

/// The `Video BIOS:` line of the NVIDIA driver's information file
fn nvidia_vbios(info: &str) -> Option<String> {
    info.lines()
        .find_map(|l| l.strip_prefix("Video BIOS:"))
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

/// What sysfs tells about a device dom0 drives
fn enrich(
    d: &mut Device,
    vms: &BTreeMap<String, Vec<String>>,
    codecs: &BTreeMap<String, Vec<String>>,
) {
    let sys = format!("/sys/bus/pci/devices/{}", d.slot);
    d.vms = vms.get(&d.slot).cloned().unwrap_or_default();
    match d.class {
        DeviceClass::Gpu => {
            d.firmware = read(format!("{sys}/vbios_version")).or_else(|| {
                fs::read_to_string(format!("/proc/driver/nvidia/gpus/{}/information", d.slot))
                    .ok()
                    .and_then(|i| nvidia_vbios(&i))
            });
        }
        DeviceClass::Audio => d.codecs = codecs.get(&d.slot).cloned().unwrap_or_default(),
        DeviceClass::Network => {
            if let Some(i) = dir_names(format!("{sys}/net")).into_iter().next() {
                d.mac = read(format!("{sys}/net/{i}/address"));
                d.interface = Some(i);
            }
        }
        _ => {}
    }
}

/// NVMe controllers (model, firmware, serial) and SATA/SCSI disks
fn drives() -> Vec<Drive> {
    let size = |b: &str| read_num::<u64>(format!("/sys/block/{b}/size")).map(|s| s * 512);
    let mut v = Vec::new();
    for c in dir_names("/sys/class/nvme") {
        let base = format!("/sys/class/nvme/{c}");
        let ns = dir_names(&base)
            .into_iter()
            .find(|n| n.starts_with(&format!("{c}n")));
        v.push(Drive {
            size_bytes: ns.as_deref().and_then(size),
            name: ns.unwrap_or_else(|| c.clone()),
            model: read(format!("{base}/model")),
            firmware: read(format!("{base}/firmware_rev")),
            serial: read(format!("{base}/serial")),
        });
    }
    for b in dir_names("/sys/block")
        .into_iter()
        .filter(|b| b.starts_with("sd"))
    {
        let dev = format!("/sys/block/{b}/device");
        let model = [read(format!("{dev}/vendor")), read(format!("{dev}/model"))]
            .into_iter()
            .flatten()
            .filter(|s| s != "ATA")
            .collect::<Vec<_>>()
            .join(" ");
        // udev's database is world-readable; sysfs has no serial for SATA
        let serial = read(format!("/sys/block/{b}/dev")).and_then(|mm| {
            fs::read_to_string(format!("/run/udev/data/b{mm}"))
                .ok()?
                .lines()
                .find_map(|l| l.strip_prefix("E:ID_SERIAL_SHORT="))
                .map(String::from)
        });
        v.push(Drive {
            size_bytes: size(&b),
            name: b.clone(),
            model: (!model.is_empty()).then_some(model),
            firmware: read(format!("{dev}/rev")),
            serial,
        });
    }
    v.retain(|d| d.size_bytes != Some(0));
    v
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

/// Full against design capacity in percent (energy_* or charge_*)
fn health(full: Option<u64>, design: Option<u64>) -> Option<u32> {
    let (f, d) = (full?, design?);
    (d > 0).then(|| (f * 100 / d) as u32)
}

/// The machine's batteries (not those of a mouse: scope Device)
fn batteries() -> Vec<Battery> {
    dir_names("/sys/class/power_supply")
        .into_iter()
        .filter_map(|n| {
            let p = format!("/sys/class/power_supply/{n}");
            let f = |k: &str| read(format!("{p}/{k}"));
            if f("type")? != "Battery" || f("scope").as_deref() == Some("Device") {
                return None;
            }
            let num = |k: &str| read_num::<u64>(format!("{p}/{k}"));
            Some(Battery {
                vendor: dmi_value(f("manufacturer")),
                model: dmi_value(f("model_name")),
                technology: f("technology"),
                capacity: read_num(format!("{p}/capacity")),
                status: f("status"),
                health: health(num("energy_full"), num("energy_full_design"))
                    .or_else(|| health(num("charge_full"), num("charge_full_design"))),
                cycles: read_num(format!("{p}/cycle_count")),
                name: n,
            })
        })
        .collect()
}

/// What a USB device is, from its interface classes
fn usb_kind(classes: &[String]) -> &'static str {
    let has = |c: &str| classes.iter().any(|x| x.eq_ignore_ascii_case(c));
    [
        ("0e", "webcam"),
        ("e0", "bluetooth"),
        ("08", "storage"),
        ("02", "network"),
        ("0a", "network"),
        ("01", "audio"),
        ("0b", "smartcard"),
        ("03", "input"),
    ]
    .into_iter()
    .find(|(c, _)| has(c))
    .map_or("other", |(_, k)| k)
}

/// USB devices on dom0's own controllers (hubs left out)
fn usb_devices() -> Vec<UsbDevice> {
    const BUS: &str = "/sys/bus/usb/devices";
    let names = dir_names(BUS);
    names
        .iter()
        .filter(|n| !n.contains(':') && !n.starts_with("usb"))
        .filter_map(|n| {
            let f = |k: &str| read(format!("{BUS}/{n}/{k}"));
            if f("bDeviceClass").as_deref() == Some("09") {
                return None;
            }
            let ifaces: Vec<&String> = names
                .iter()
                .filter(|i| {
                    i.strip_prefix(n.as_str())
                        .is_some_and(|r| r.starts_with(':'))
                })
                .collect();
            let classes: Vec<String> = ifaces
                .iter()
                .filter_map(|i| read(format!("{BUS}/{i}/bInterfaceClass")))
                .collect();
            let drivers: BTreeSet<String> = ifaces
                .iter()
                .filter_map(|i| link_name(format!("{BUS}/{i}/driver")))
                .collect();
            Some(UsbDevice {
                id: format!("{}:{}", f("idVendor")?, f("idProduct")?),
                vendor: f("manufacturer"),
                product: f("product"),
                kind: usb_kind(&classes).to_string(),
                drivers: drivers.into_iter().collect(),
            })
        })
        .collect()
}

fn usb_inventory() -> Vec<UsbInventory> {
    registry::section::<UsbSection>("usb")
        .map(|s| {
            s.devices
                .into_iter()
                .map(|d| UsbInventory {
                    owner: d.default_owner.unwrap_or_else(|| "-".into()),
                    name: d.name,
                    id: d.id,
                })
                .collect()
        })
        .unwrap_or_default()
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

fn hardware(
    xl: Option<&str>,
    cpuinfo: &str,
    lspci: Option<&str>,
    df: Option<&str>,
    names: &[String],
) -> Hardware {
    let num = |k: &str| xl.and_then(|i| xl_field(i, k)?.parse::<u64>().ok());
    let (vms, codecs) = (passthrough(names), audio_codecs());
    let mut devices = lspci.map(pci_devices).unwrap_or_default();
    for d in &mut devices {
        enrich(d, &vms, &codecs);
    }
    Hardware {
        cpu: cpuinfo_field(cpuinfo, "model name"),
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
        devices,
        drives: drives(),
        disk: df.and_then(disk),
        batteries: batteries(),
        usb: usb_devices(),
        usb_inventory: usb_inventory(),
    }
}

/// `systemctl show -p Id,LoadState,ActiveState` of the registry's domains:
/// the ones this machine has (loaded) and the running ones
fn vms(show: &str) -> Vms {
    let mut v = Vms::default();
    for block in show.split("\n\n") {
        let field = |k: &str| {
            block
                .lines()
                .find_map(|l| l.strip_prefix(k)?.strip_prefix('='))
        };
        if field("LoadState") != Some("loaded") {
            continue;
        }
        v.total += 1;
        if matches!(
            field("ActiveState"),
            Some("active" | "activating" | "reloading" | "refreshing")
        ) {
            v.running += 1;
        }
    }
    v
}

/// Leaves out what identifies the machine or its owner
fn anonymize(f: &mut Fetch) {
    f.shared = true;
    f.user.clear();
    f.host.clear();
    f.machine.serial = None;
    f.system.config_rev = None;
    for d in &mut f.hardware.drives {
        d.serial = None;
    }
    for d in &mut f.hardware.devices {
        d.mac = None;
    }
}

fn collect(share: bool) -> Fetch {
    let domains = registry::domains().unwrap_or_default();
    let units: Vec<String> = domains.iter().map(|d| d.service()).collect();
    let names: Vec<String> = domains.iter().map(|d| d.name.clone()).collect();
    // The programs in parallel: together they take as long as the slowest
    let (xl, lspci, df, nixos, json, rev, show) = thread::scope(|s| {
        let out = |prog: &'static str, args: Vec<String>| {
            s.spawn(move || sys::output(prog, args).filter(|o| !o.trim().is_empty()))
        };
        let strs = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        // Level 1 of dom0/tools/privileges.nix; without the rule: no
        // password prompt (-n), the values from /sys and /proc only
        let xl = out("sudo", strs(&["-n", "xl", "info"]));
        let lspci = out("lspci", strs(&["-vmm", "-k", "-D"]));
        let df = out("df", strs(&["-B1", "--output=size,used,avail", "/"]));
        let nixos = out("nixos-version", Vec::new());
        let json = out("nixos-version", strs(&["--json"]));
        let rev = out("nixos-version", strs(&["--configuration-revision"]));
        let show = (!units.is_empty()).then(|| {
            let mut a = strs(&["show", "-p", "Id,LoadState,ActiveState"]);
            a.extend(units.iter().cloned());
            out("systemctl", a)
        });
        let j = |h: thread::ScopedJoinHandle<'_, Option<String>>| h.join().ok().flatten();
        (
            j(xl),
            j(lspci),
            j(df),
            j(nixos),
            j(json),
            j(rev),
            show.and_then(j),
        )
    });
    let cpuinfo = read("/proc/cpuinfo").unwrap_or_default();
    let mut f = Fetch {
        user: std::env::var("USER").unwrap_or_default(),
        host: read("/proc/sys/kernel/hostname").unwrap_or_default(),
        shared: false,
        machine: machine(),
        platform: platform(xl.as_deref(), &cpuinfo),
        system: system(xl.as_deref(), nixos, json, rev),
        hardware: hardware(
            xl.as_deref(),
            &cpuinfo,
            lspci.as_deref(),
            df.as_deref(),
            &names,
        ),
        vms: vms(show.as_deref().unwrap_or_default()),
    };
    if share {
        anonymize(&mut f);
    }
    f
}

fn gib(mib: u64) -> String {
    format!("{:.1} GiB", mib as f64 / 1024.0)
}

/// Decimal sizes, as drives are sold
fn size(bytes: u64) -> String {
    let gb = bytes as f64 / 1e9;
    if gb >= 1000.0 {
        format!("{:.1} TB", gb / 1000.0)
    } else {
        format!("{gb:.0} GB")
    }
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

/// The parts that are known, joined by ", "
fn join(parts: impl IntoIterator<Item = Option<String>>) -> String {
    parts.into_iter().flatten().collect::<Vec<_>>().join(", ")
}

/// The label of a device class
fn label(c: DeviceClass) -> &'static str {
    match c {
        DeviceClass::Gpu => "GPU",
        DeviceClass::Network => "Network",
        DeviceClass::Storage => "Storage",
        DeviceClass::Audio => "Audio",
        DeviceClass::Usb => "USB",
        DeviceClass::Other => "PCI",
    }
}

/// "Realtek RTL8821CE … → sys-net (rtw88_8821ce)", "AMD/ATI Lucienne
/// (amdgpu, VBIOS 113-LUCIENNE-019)"
fn device_text(d: &Device) -> String {
    let name = format!("{} {}", d.vendor, d.name);
    let held = d.driver.as_deref() == Some("pciback");
    let module = d.modules.first().cloned();
    let mut s = if held {
        let to = if d.vms.is_empty() {
            "passthrough".to_string()
        } else {
            d.vms.join(", ")
        };
        format!("{name} → {to}")
    } else {
        name
    };
    let details = join([
        if held {
            module
        } else {
            d.driver.clone().or(module)
        },
        d.firmware.as_ref().map(|f| format!("VBIOS {f}")),
        d.interface.as_ref().map(|i| match &d.mac {
            Some(m) => format!("{i} {m}"),
            None => i.clone(),
        }),
        (!held && !d.vms.is_empty()).then(|| format!("passthrough to {}", d.vms.join(", "))),
    ]);
    if !details.is_empty() {
        s.push_str(&format!(" ({details})"));
    }
    if !d.codecs.is_empty() {
        s.push_str(&format!(": {}", d.codecs.join(", ")));
    }
    s
}

fn drive_text(d: &Drive) -> String {
    let mut s = format!("{} {}", d.name, d.model.as_deref().unwrap_or("?"));
    let details = join([
        d.size_bytes.map(size),
        d.firmware.as_ref().map(|f| format!("firmware {f}")),
        d.serial.as_ref().map(|s| format!("serial {s}")),
    ]);
    if !details.is_empty() {
        s.push_str(&format!(" ({details})"));
    }
    s
}

fn battery_text(b: &Battery) -> String {
    let name = [
        b.vendor.as_deref(),
        b.model.as_deref(),
        b.technology.as_deref(),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>()
    .join(" ");
    let charge = match (b.capacity, &b.status) {
        (Some(c), Some(s)) => Some(format!("{c} % ({s})")),
        (Some(c), None) => Some(format!("{c} %")),
        (None, s) => s.clone(),
    };
    let rest = join([
        charge,
        b.health.map(|h| format!("health {h} %")),
        b.cycles.filter(|&c| c > 0).map(|c| format!("{c} cycles")),
    ]);
    match (name.is_empty(), rest.is_empty()) {
        (true, _) => format!("{} {rest}", b.name).trim_end().to_string(),
        (false, true) => name,
        (false, false) => format!("{name}, {rest}"),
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
    let p = &f.platform;
    let firmware = join([
        p.boot.clone(),
        p.secure_boot
            .map(|on| format!("Secure Boot {}", if on { "on" } else { "off" })),
        p.tpm.as_ref().map(|t| format!("TPM {t}")),
    ]);
    if !firmware.is_empty() {
        l.push(("Firmware", firmware));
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
    let revs = join([
        s.config_rev
            .as_deref()
            .map(|r| format!("config {}", short(r))),
        s.nox_rev.as_deref().map(|r| format!("NoX {}", short(r))),
        s.nixpkgs_rev
            .as_deref()
            .map(|r| format!("nixpkgs {}", short(r))),
    ]);
    if !revs.is_empty() {
        l.push(("Revisions", revs));
    }
    if let Some(u) = s.uptime_secs {
        l.push(("Uptime", uptime(u)));
    }
    let h = &f.hardware;
    let threads = join([
        h.threads.map(|t| format!("{t} threads")),
        h.dom0_vcpus.map(|v| format!("dom0 {v} vCPUs")),
    ]);
    match (&h.cpu, threads.is_empty()) {
        (Some(c), false) => l.push(("CPU", format!("{c} ({threads})"))),
        (Some(c), true) => l.push(("CPU", c.clone())),
        (None, false) => l.push(("CPU", threads)),
        (None, true) => {}
    }
    let virt = join([
        p.iommu.map(|on| {
            let kind = p
                .iommu_kind
                .as_ref()
                .map(|k| format!(" ({k})"))
                .unwrap_or_default();
            format!("IOMMU {}{kind}", if on { "on" } else { "off" })
        }),
        p.microcode.as_ref().map(|m| format!("microcode {m}")),
    ]);
    if !virt.is_empty() {
        l.push(("Platform", virt));
    }
    let mem = join([
        h.memory_mib.map(gib),
        h.memory_free_mib.map(|f| format!("{} free", gib(f))),
        h.dom0_memory_mib.map(|d| format!("dom0 {}", gib(d))),
    ]);
    if !mem.is_empty() {
        l.push(("Memory", mem));
    }
    for class in [
        DeviceClass::Gpu,
        DeviceClass::Audio,
        DeviceClass::Network,
        DeviceClass::Storage,
        DeviceClass::Usb,
        DeviceClass::Other,
    ] {
        for d in h.devices.iter().filter(|d| d.class == class) {
            l.push((label(class), device_text(d)));
        }
    }
    for d in &h.drives {
        l.push(("Drive", drive_text(d)));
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
    for b in &h.batteries {
        l.push(("Battery", battery_text(b)));
    }
    for u in &h.usb {
        let name = join([u.vendor.clone(), u.product.clone()]).replace(", ", " ");
        let inv = h.usb_inventory.iter().find(|i| i.id == u.id);
        let mut s = format!("{} {}", u.kind, u.id);
        if !name.is_empty() {
            s.push_str(&format!(" {name}"));
        }
        if let Some(i) = inv {
            s.push_str(&format!(" [{}]", i.name));
        }
        if !u.drivers.is_empty() {
            s.push_str(&format!(" ({})", u.drivers.join(", ")));
        }
        l.push(("USB device", s));
    }
    // The inventory's devices not on a dom0 controller: where they go
    for i in h
        .usb_inventory
        .iter()
        .filter(|i| !h.usb.iter().any(|u| u.id == i.id))
    {
        l.push((
            "USB inventory",
            format!("{} {} → {}", i.name, i.id, i.owner),
        ));
    }
    let v = &f.vms;
    l.push(("VMs", format!("{} running of {}", v.running, v.total)));
    dedup(l)
}

/// Equal lines next to each other once, with a count
fn dedup(lines: Vec<(&'static str, String)>) -> Vec<(&'static str, String)> {
    let mut out: Vec<(&'static str, String, usize)> = Vec::new();
    for (k, v) in lines {
        match out.last_mut() {
            Some((lk, lv, n)) if *lk == k && *lv == v => *n += 1,
            _ => out.push((k, v, 1)),
        }
    }
    out.into_iter()
        .map(|(k, v, n)| {
            if n > 1 {
                (k, format!("{v} ×{n}"))
            } else {
                (k, v)
            }
        })
        .collect()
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
    let title = if f.shared {
        "nox fetch --share".to_string()
    } else {
        format!("{}@{}", f.user, f.host)
    };
    let mut right = vec![paint("1", &title), "-".repeat(title.chars().count())];
    let vals = lines(f);
    let width = vals.iter().map(|(k, _)| k.len()).max().unwrap_or(0);
    right.extend(vals.iter().map(|(k, v)| {
        // Names from firmware and devices: no control characters
        let v = out::untrusted_line(v);
        format!("{}  {v}", paint("1;36", &format!("{k:width$}")))
    }));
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

pub fn main(share: bool) -> ExitCode {
    let f = collect(share);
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

    const LSPCI: &str = "Slot:\t0000:00:00.2\nClass:\tIOMMU\nVendor:\tAdvanced Micro Devices, Inc. [AMD]\nDevice:\tRenoir/Cezanne IOMMU\n\n\
Slot:\t0000:01:00.0\nClass:\tNetwork controller\nVendor:\tRealtek Semiconductor Co., Ltd.\nDevice:\tRTL8821CE 802.11ac PCIe Wireless Network Adapter\nSVendor:\tHewlett-Packard Company\nDriver:\tpciback\nModule:\trtw88_8821ce\n\n\
Slot:\t0000:02:00.0\nClass:\tNon-Volatile memory controller\nVendor:\tMicron Technology Inc\nDevice:\t2210 NVMe SSD [Cobain]\nDriver:\tnvme\nModule:\tnvme\n\n\
Slot:\t0000:03:00.0\nClass:\tVGA compatible controller\nVendor:\tAdvanced Micro Devices, Inc. [AMD/ATI]\nDevice:\tLucienne\nDriver:\tamdgpu\nModule:\tamdgpu\n\n\
Slot:\t0000:03:00.6\nClass:\tAudio device\nVendor:\tAdvanced Micro Devices, Inc. [AMD]\nDevice:\tRyzen HD Audio Controller\nDriver:\tsnd_hda_intel\nModule:\tsnd_hda_intel\n\n\
Slot:\t0000:05:00.0\nClass:\tEthernet controller\nVendor:\tIntel Corporation\nDevice:\tEthernet Controller I225-V\nDriver:\tigc\nModule:\tigc\n\n\
Slot:\t0000:06:00.0\nClass:\tSMBus\nVendor:\tFoo Inc.\nDevice:\tBar\nDriver:\tpciback\n";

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
    fn pci_devices_by_class() {
        let d = pci_devices(LSPCI);
        let names: Vec<_> = d
            .iter()
            .map(|d| (d.class, d.vendor.as_str(), d.driver.as_deref()))
            .collect();
        assert_eq!(
            names,
            [
                (DeviceClass::Network, "Realtek", Some("pciback")),
                (DeviceClass::Storage, "Micron", Some("nvme")),
                (DeviceClass::Gpu, "AMD/ATI", Some("amdgpu")),
                (DeviceClass::Audio, "AMD", Some("snd_hda_intel")),
                (DeviceClass::Network, "Intel", Some("igc")),
                // Other class, but held for passthrough
                (DeviceClass::Other, "Foo", Some("pciback")),
            ]
        );
        assert_eq!(d[0].modules, ["rtw88_8821ce"]);
    }

    #[test]
    fn device_lines() {
        let mut d = pci_devices(LSPCI);
        d[0].vms = vec!["sys-net".into()];
        assert_eq!(
            device_text(&d[0]),
            "Realtek RTL8821CE 802.11ac PCIe Wireless Network Adapter → sys-net (rtw88_8821ce)"
        );
        d[2].firmware = Some("113-LUCIENNE-019".into());
        d[2].vms = vec!["sys-gui".into()];
        assert_eq!(
            device_text(&d[2]),
            "AMD/ATI Lucienne (amdgpu, VBIOS 113-LUCIENNE-019, passthrough to sys-gui)"
        );
        d[3].codecs = vec!["Realtek ALC236".into()];
        assert_eq!(
            device_text(&d[3]),
            "AMD Ryzen HD Audio Controller (snd_hda_intel): Realtek ALC236"
        );
        d[4].interface = Some("enp5s0".into());
        d[4].mac = Some("aa:bb:cc:dd:ee:ff".into());
        assert_eq!(
            device_text(&d[4]),
            "Intel Ethernet Controller I225-V (igc, enp5s0 aa:bb:cc:dd:ee:ff)"
        );
        assert_eq!(device_text(&d[5]), "Foo Bar → passthrough");
    }

    #[test]
    fn small_parsers() {
        assert_eq!(full_slot("01:00.0"), "0000:01:00.0");
        assert_eq!(full_slot("0000:01:00.0"), "0000:01:00.0");
        assert_eq!(
            codec_name("Codec: Realtek ALC236\nAddress: 0\n").as_deref(),
            Some("Realtek ALC236")
        );
        assert_eq!(
            nvidia_vbios("Model: \t GeForce\nVideo BIOS: \t 94.07.4a.00.0c\n").as_deref(),
            Some("94.07.4a.00.0c")
        );
        assert_eq!(secure_boot(&[6, 0, 0, 0, 1]), Some(true));
        assert_eq!(secure_boot(&[6, 0, 0, 0, 0]), Some(false));
        assert_eq!(secure_boot(&[]), None);
        assert_eq!(health(Some(30000), Some(40000)), Some(75));
        assert_eq!(health(Some(1), Some(0)), None);
        assert_eq!(usb_kind(&["03".into(), "0E".into()]), "webcam");
        assert_eq!(usb_kind(&["e0".into()]), "bluetooth");
        assert_eq!(usb_kind(&[]), "other");
        assert_eq!(size(512_110_190_592), "512 GB");
        assert_eq!(size(2_000_398_934_016), "2.0 TB");
        assert_eq!(vendor("Intel Corporation"), "Intel");
        assert_eq!(vendor("Micron Technology Inc"), "Micron");
        assert_eq!(vendor("Realtek Semiconductor Co., Ltd."), "Realtek");
    }

    #[test]
    fn vms_from_systemctl_show() {
        let show = "Id=microvm@a.service\nLoadState=loaded\nActiveState=active\n\n\
                    Id=microvm@b.service\nLoadState=loaded\nActiveState=inactive\n\n\
                    Id=microvm@c.service\nLoadState=not-found\nActiveState=inactive\n";
        assert_eq!(
            vms(show),
            Vms {
                total: 2,
                running: 1
            }
        );
    }

    #[test]
    fn df_meminfo() {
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
        assert_eq!(dmi_value(Some("SerialNumber".into())), None);
        assert_eq!(dmi_value(Some("HP".into())).as_deref(), Some("HP"));
    }

    #[test]
    fn share_leaves_out_identifiers() {
        let mut f = Fetch {
            user: "alice".into(),
            host: "box".into(),
            machine: Machine {
                serial: Some("SER123".into()),
                ..Machine::default()
            },
            system: System {
                config_rev: Some("abcdef1234".into()),
                ..System::default()
            },
            hardware: Hardware {
                drives: vec![Drive {
                    name: "nvme0n1".into(),
                    serial: Some("DISK42".into()),
                    ..Drive::default()
                }],
                devices: vec![Device {
                    class: DeviceClass::Network,
                    interface: Some("eth0".into()),
                    mac: Some("aa:bb:cc:dd:ee:ff".into()),
                    ..Device::default()
                }],
                ..Hardware::default()
            },
            ..Fetch::default()
        };
        anonymize(&mut f);
        let all = text(&f, false).join("\n") + &serde_json::to_string(&f).unwrap();
        for secret in ["alice", "box", "SER123", "abcdef", "DISK42", "aa:bb"] {
            assert!(!all.contains(secret), "{secret} left in --share output");
        }
        assert!(f.shared && all.contains("nox fetch --share"));
    }

    #[test]
    fn equal_lines_once_with_count() {
        let l = dedup(vec![
            ("USB", "x".into()),
            ("USB", "x".into()),
            ("USB", "y".into()),
        ]);
        assert_eq!(l, [("USB", "x ×2".to_string()), ("USB", "y".to_string())]);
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
