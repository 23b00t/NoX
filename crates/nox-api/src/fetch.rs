//! `nox fetch`: the system at a glance (like fastfetch). Every value that
//! cannot be read on this machine is null (or empty), never an error.

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Fetch {
    pub user: String,
    pub host: String,
    pub machine: Machine,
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
    /// Readable for the user in dom0 (NoX makes it so, dom0/tools)
    pub serial: Option<String>,
    pub bios: Option<String>,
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
    /// tree with changes; null: built without one, e.g. a path: copy)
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
    /// Display controllers (lspci), e.g. "AMD Cezanne [Radeon Vega]"
    pub gpus: Vec<String>,
    /// The file system of `/`
    pub disk: Option<Disk>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Disk {
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub free_bytes: u64,
}

/// The domains of this machine (registry), as `nox list` sees them
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Vms {
    pub total: u32,
    pub running: u32,
    /// Running VMs on an old store image (`nox restart --stale`)
    pub stale: u32,
    pub image_domains: u32,
    /// Store groups in use
    pub groups: Vec<String>,
}
