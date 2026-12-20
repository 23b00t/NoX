//! `nox dns [native|default]`: sys-net's resolver, which every VM (through
//! sys-firewall) and dom0 ask

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum DnsMode {
    /// The DNS servers the network hands out by DHCP (nox.dns not set)
    Dhcp,
    /// nox.dns.servers
    Servers,
    /// nox.dns.doh, through dnscrypt-proxy
    Doh,
    /// `nox dns native`: the network's DNS until sys-net restarts
    Native,
}

/// `nox dns`, `nox dns native`, `nox dns default`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Dns {
    /// What nox.dns sets (never `native`)
    pub configured: DnsMode,
    /// What runs now: `configured`, or `native` after `nox dns native`
    pub mode: DnsMode,
    /// The servers sys-net forwards to (empty with `doh`, and when the
    /// network hands out none)
    pub servers: Vec<String>,
    /// Number of DoH servers (`doh` only)
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub doh: Option<u32>,
}
