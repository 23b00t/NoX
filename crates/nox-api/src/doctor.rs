//! `nox doctor`

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum CheckStat {
    Pass,
    Fail,
    Warn,
    Skip,
}

/// One check row
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Check {
    pub stat: CheckStat,
    pub check: String,
    pub detail: String,
    /// Lines below the row (e.g. every new kernel error)
    #[serde(default)]
    pub more: Vec<String>,
}

/// `nox doctor`: every check, whatever -v says; a failed check makes the
/// reply's error `failed`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct Doctor {
    pub checks: Vec<Check>,
    pub pass: u32,
    pub fail: u32,
    pub warn: u32,
    pub skip: u32,
}

/// `nox doctor --ack`: the error lines this call acknowledged (known from
/// now on; empty: nothing was pending)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct DoctorAck {
    pub known: Vec<String>,
}
