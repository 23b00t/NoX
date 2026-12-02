//! `nox list`, `nox start|stop|restart`, `nox mic`

use serde::{Deserialize, Serialize};

/// A domain's life-cycle state, from its systemd unit (microvm@<vm> /
/// xen-image@<vm>) alone: the unit runs exactly as long as the Xen domain
/// (the runner starts and destroys it), and reading it needs no sudo,
/// unlike xl (`xl list -l` also hangs on oxenstored since Xen 4.22)
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum VmState {
    Running,
    Starting,
    Stopping,
    Stopped,
    Failed,
    /// No such unit on this machine (registry VM of another host)
    Unknown,
}

impl VmState {
    /// From systemd's ActiveState
    pub fn from_systemd(active: &str) -> VmState {
        match active {
            "active" | "reloading" | "refreshing" => VmState::Running,
            "activating" => VmState::Starting,
            "deactivating" => VmState::Stopping,
            "inactive" => VmState::Stopped,
            "failed" => VmState::Failed,
            _ => VmState::Unknown,
        }
    }
}

/// Whether a running VM boots the current store image
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum ImageState {
    Ok,
    /// Its store image differs from the current one (restart it)
    Stale,
    /// Not running, or its runner has no store image
    None,
}

/// One row of `nox list`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct VmStatus {
    pub name: String,
    #[serde(default)]
    pub short: Option<String>,
    /// systemd unit without `.service`
    pub unit: String,
    pub state: VmState,
    /// systemd's raw fields: ActiveState, SubState, UnitFileState (empty
    /// when systemd does not know them)
    pub active: String,
    pub sub: String,
    pub enabled: String,
    /// registry `storeGroup`
    #[serde(default)]
    pub group: Option<String>,
    pub image: ImageState,
    /// `nox rollback`: `gen <n>` or `mark` while rolled back
    #[serde(default)]
    pub rollback: Option<String>,
    pub disposable: bool,
    /// An image domain (Whonix, kali), not a MicroVM
    pub image_domain: bool,
}

/// `nox list`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct VmList {
    pub vms: Vec<VmStatus>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum VmAction {
    Start,
    Stop,
    Restart,
}

/// What `nox start|stop|restart` did to one VM
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct VmActionResult {
    pub vm: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// `nox start|stop|restart`: one result per VM, in order; a failure stops
/// nothing but the VM it hit (the reply's error says how many failed)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct VmActions {
    pub action: VmAction,
    /// `--fresh`: the disposables' volumes were set aside first
    pub fresh: bool,
    pub results: Vec<VmActionResult>,
}

/// `nox mic on|off|status`: whether the VMs may record
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Mic {
    pub on: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn states() {
        assert_eq!(VmState::from_systemd("active"), VmState::Running);
        assert_eq!(VmState::from_systemd("activating"), VmState::Starting);
        assert_eq!(VmState::from_systemd("inactive"), VmState::Stopped);
        assert_eq!(VmState::from_systemd(""), VmState::Unknown);
        assert_eq!(
            serde_json::to_string(&VmState::Stopping).unwrap(),
            r#""stopping""#
        );
    }

    #[test]
    fn status_field_names() {
        let s = VmStatus {
            name: "chat".into(),
            short: Some("c".into()),
            unit: "microvm@chat".into(),
            state: VmState::Running,
            active: "active".into(),
            sub: "running".into(),
            enabled: "enabled".into(),
            group: Some("desktop".into()),
            image: ImageState::Stale,
            rollback: None,
            disposable: false,
            image_domain: false,
        };
        let v: serde_json::Value = serde_json::to_value(&s).unwrap();
        assert_eq!(v["imageDomain"], false);
        assert_eq!(v["image"], "stale");
        assert_eq!(v["state"], "running");
    }
}
