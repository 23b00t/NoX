//! `nox pull …`, `nox copy …`

use serde::{Deserialize, Serialize};

/// A file in a VM's ~/outbox
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct OutboxFile {
    pub name: String,
    /// Bytes, as the VM announces it
    pub size: u64,
}

/// `nox pull <vm>`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Outbox {
    pub vm: String,
    pub files: Vec<OutboxFile>,
}

/// `nox pull <vm> <file>`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Pulled {
    pub vm: String,
    pub file: String,
    /// Where it landed in dom0 (~/Incoming/<vm>/<file>)
    pub path: String,
    pub size: u64,
}

/// `nox copy [-m] [-n] [--max b] [<from-vm>] <to-vm> <path>…`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CopyReport {
    /// None: from dom0
    #[serde(default)]
    pub from: Option<String>,
    pub to: String,
    pub paths: Vec<String>,
    /// What is (or with -n would be) sent, as nox-pack counts it; `bytes` is
    /// rounded up from the summary nox-pack prints (IEC, e.g. 1.5K)
    pub entries: u64,
    pub bytes: u64,
    /// false with -n
    pub sent: bool,
    /// The broker's answer (`ok …`), None with -n
    #[serde(default)]
    pub answer: Option<String>,
    /// -m: the sources were removed
    pub moved: bool,
}
