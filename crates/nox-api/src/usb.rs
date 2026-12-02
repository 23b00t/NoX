//! `nox usb …`, `nox input …`

use serde::{Deserialize, Serialize};

/// How a device got to its owner
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum UsbVia {
    /// Attached to a VM (`nox usb attach`, defaultOwner)
    Assignment,
    /// Input device let into dom0 until unplugged (`nox usb allow-input`)
    AllowInput,
    /// Input device of the registry whitelist (defaultOwner `host`)
    InputWhitelist,
}

/// One device in sys-usb (`nox usb list`)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsbDevice {
    pub busid: String,
    /// vendor:product
    pub id: String,
    /// The registry name, else the product name sys-usb reports
    pub name: String,
    /// The registry knows it (hardware.usb)
    pub registered: bool,
    /// A Bluetooth adapter
    pub bluetooth: bool,
    /// `sys-usb`, `dom0` or the VM that has it
    pub owner: String,
    /// None: it stays in sys-usb
    #[serde(default)]
    pub via: Option<UsbVia>,
}

/// `nox usb list`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct UsbList {
    pub devices: Vec<UsbDevice>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum UsbChangeKind {
    Attached,
    /// It was attached to that VM already, nothing done
    AlreadyAttached,
    /// Back in sys-usb (stays there until unplugged, defaultOwner too)
    Detached,
    /// Goes to dom0 until unplugged
    InputAllowed,
}

/// `nox usb attach|detach|allow-input`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct UsbChange {
    pub busid: String,
    pub id: String,
    /// The VM it went to or came from (None for allow-input)
    #[serde(default)]
    pub vm: Option<String>,
    pub change: UsbChangeKind,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum InputChangeKind {
    Attached,
    AlreadyAttached,
    /// Not plugged in: skipped
    NotPresent,
    Detached,
    Failed,
}

/// One device of `nox input to|back`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct InputResult {
    /// Registry name
    pub device: String,
    pub change: InputChangeKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// `nox input to <vm>` / `nox input back [vm]`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct InputChange {
    /// to: the VM; back: the VM given, None for "wherever they are"
    #[serde(default)]
    pub vm: Option<String>,
    pub devices: Vec<InputResult>,
}
