//! `nox printers`

use serde::{Deserialize, Serialize};

/// An IPP printer sys-print found (TCP 631)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Printer {
    pub address: String,
    pub name: String,
    pub model: String,
}

/// `nox printers`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Printers {
    /// The local networks sys-net named, as scanned
    pub networks: Vec<String>,
    pub printers: Vec<Printer>,
}
