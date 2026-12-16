//! `nox fetch`: the system at a glance (like fastfetch). Every value that
//! cannot be read on this machine is null (or empty), never an error.
//! `nox fetch --share` leaves out what identifies the machine or its owner
//! (serial numbers, MAC addresses, user, host, the config's commit): `shared`
//! is true then and those fields are null or empty.

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Fetch {
    /// Empty with --share
    pub user: String,
    /// Empty with --share
    pub host: String,
    /// --share: the identifying values are left out
    pub shared: bool,
    pub machine: Machine,
    pub platform: Platform,
    pub system: System,
    pub hardware: Hardware,
    pub vms: Vms,
}

/// The computer, from the firmware (DMI)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Machine {
    pub vendor: Option<String>,
    pub model: Option<String>,
    /// Product version (many vendors put the model there)
    pub version: Option<String>,
    /// Readable for the user in dom0 (NoX makes it so, dom0/tools); null
    /// with --share
    pub serial: Option<String>,
    pub bios: Option<String>,
}

/// Firmware and CPU features that matter for Xen and passthrough
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Platform {
    /// "UEFI" or "BIOS"
    pub boot: Option<String>,
    /// Secure Boot state from the EFI variable (null: not UEFI or unreadable)
    pub secure_boot: Option<bool>,
    /// TPM version, e.g. "2.0" (null: no TPM visible)
    pub tpm: Option<String>,
    /// Xen can pass devices through (IOMMU on: `xl info` virt_caps has
    /// `hvm_directio`); null without the sudo rule for `xl info`
    pub iommu: Option<bool>,
    /// "AMD-Vi" or "VT-d", from the CPU vendor
    pub iommu_kind: Option<String>,
    /// CPU microcode revision (/proc/cpuinfo)
    pub microcode: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct System {
    /// `nixos-version`, e.g. "27.05.20261209.a349d4b (Axolotl)"
    pub nixos: Option<String>,
    pub kernel: Option<String>,
    pub xen: Option<String>,
    /// The boot default's generation number
    pub generation: Option<u32>,
    /// The generation the machine booted (null: no longer in the profile)
    pub booted_generation: Option<u32>,
    /// The running system is not the boot default (`switch-to-configuration
    /// test`, or a generation switched away from)
    pub test: bool,
    /// The boot default is another system than the booted one (a reboot
    /// brings it: kernel, Xen, initrd)
    pub reboot_pending: bool,
    /// The config's commit of the running system (`-dirty`: built from a
    /// tree with changes; null: built without one, e.g. a path: copy, or
    /// --share)
    pub config_rev: Option<String>,
    /// NoX's commit in that config's flake.lock
    pub nox_rev: Option<String>,
    pub nixpkgs_rev: Option<String>,
    pub uptime_secs: Option<u64>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Hardware {
    pub cpu: Option<String>,
    /// Physical CPU threads (Xen's `nr_cpus`; dom0 itself sees only its vCPUs)
    pub threads: Option<u32>,
    pub dom0_vcpus: Option<u32>,
    /// Xen's memory in MiB: the whole machine and what no domain uses
    pub memory_mib: Option<u64>,
    pub memory_free_mib: Option<u64>,
    /// dom0's own memory in MiB
    pub dom0_memory_mib: Option<u64>,
    /// PCI devices of the classes below (lspci), in slot order
    pub devices: Vec<Device>,
    /// Drives dom0 sees (NVMe, SATA/SCSI)
    pub drives: Vec<Drive>,
    /// The file system of `/`
    pub disk: Option<Disk>,
    pub batteries: Vec<Battery>,
    /// USB devices on the controllers dom0 drives itself (none when every
    /// controller is passed to sys-usb)
    pub usb: Vec<UsbDevice>,
    /// The machine's USB inventory (registry `usb.devices`) with the domain
    /// each device goes to by default
    pub usb_inventory: Vec<UsbInventory>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq, Default)]
#[serde(rename_all = "lowercase")]
pub enum DeviceClass {
    Gpu,
    Network,
    Storage,
    Audio,
    Usb,
    #[default]
    Other,
}

/// One PCI device
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Device {
    pub class: DeviceClass,
    /// lspci's class name, e.g. "Network controller"
    pub kind: String,
    /// "0000:01:00.0"
    pub slot: String,
    /// Short vendor name, e.g. "Realtek", "AMD/ATI"
    pub vendor: String,
    pub name: String,
    /// The driver bound in dom0 ("pciback": held for passthrough)
    pub driver: Option<String>,
    /// The kernel modules that can drive it (lspci -k); for a passed-through
    /// device the one its VM loads
    pub modules: Vec<String>,
    /// The domains whose runner passes this device through (`pci-devices`
    /// of /var/lib/microvms/<vm>/current)
    pub vms: Vec<String>,
    /// GPU: VBIOS version (amdgpu)
    pub firmware: Option<String>,
    /// Audio: the HDA codecs on this controller, e.g. "Realtek ALC236"
    pub codecs: Vec<String>,
    /// Network in dom0: interface name and MAC address (MAC null with --share)
    pub interface: Option<String>,
    pub mac: Option<String>,
}

/// One drive
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Drive {
    /// "nvme0n1", "sda"
    pub name: String,
    pub model: Option<String>,
    pub firmware: Option<String>,
    /// null with --share
    pub serial: Option<String>,
    pub size_bytes: Option<u64>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Disk {
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub free_bytes: u64,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Battery {
    /// "BAT0"
    pub name: String,
    pub vendor: Option<String>,
    pub model: Option<String>,
    pub technology: Option<String>,
    /// Charge now, percent
    pub capacity: Option<u32>,
    /// "Charging", "Discharging", "Full", …
    pub status: Option<String>,
    /// Full capacity against the design capacity, percent
    pub health: Option<u32>,
    pub cycles: Option<u32>,
}

/// A USB device on a controller dom0 drives
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct UsbDevice {
    /// "1209:2303"
    pub id: String,
    pub vendor: Option<String>,
    pub product: Option<String>,
    /// From the interface classes: "webcam", "bluetooth", "input",
    /// "storage", "audio", "network", "smartcard", "other"
    pub kind: String,
    /// The drivers bound to its interfaces
    pub drivers: Vec<String>,
}

/// One device of the registry's USB inventory
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct UsbInventory {
    pub name: String,
    pub id: String,
    pub owner: String,
}

/// The domains of this machine (registry, systemd)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Vms {
    pub total: u32,
    pub running: u32,
}
