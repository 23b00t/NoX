//! `nox lab …`: labTarget VMs on sys-firewall's lab bridge

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum LabState {
    Attached,
    Detached,
    NotRunning,
    /// Running, but `xl network-list` failed (no sudo rule, xl error)
    Unknown,
}

/// One registry labTarget VM (`nox lab list`)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct LabTarget {
    pub name: String,
    pub short: String,
    /// Its address on the lab bridge, as kali reaches it
    pub address: String,
    pub state: LabState,
}

/// `nox lab list`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct LabList {
    pub targets: Vec<LabTarget>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum LabChangeKind {
    Attached,
    AlreadyAttached,
    Detached,
    /// It was not on the bridge, nothing done
    NotAttached,
}

/// `nox lab attach|detach <vm>`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct LabChange {
    pub vm: String,
    pub address: String,
    pub change: LabChangeKind,
}
