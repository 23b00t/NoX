//! The machine-readable interface of `nox` (`nox --json <command>`), for
//! programs that drive it (the planned TUI, scripts).
//!
//! The contract (README "Machine-readable output"):
//! - With `--json`, stdout carries exactly one [`Reply`] and nothing else.
//!   Progress, questions (sudo, y/N) and the output of the tools nox calls
//!   go to stderr and the terminal.
//! - The exit code is the [`ErrorKind`] of the reply's error, 0 without one;
//!   without `--json` the same codes apply.
//! - `data` is the command's own type from the modules below; it may be
//!   there next to an error (e.g. `nox restart a b`: what happened to each
//!   VM, one of them failed).
//! - An optional value without one is `null` in `data`, never left out:
//!   every reply of a command has the same fields.
//! - [`SCHEMA`] goes up on an incompatible change. New fields are not one:
//!   readers ignore what they do not know.
//!
//! Commands without JSON output (run, exec, ssh, disp, clip, update,
//! rebuild, xen/nix/root, backup runs, …) refuse `--json` with a usage
//! error.

use serde::{Deserialize, Serialize};

pub mod backup;
pub mod dns;
pub mod doctor;
pub mod fetch;
pub mod lab;
pub mod printers;
pub mod rollback;
pub mod test;
pub mod transfer;
pub mod usb;
pub mod vm;

/// Version of the JSON interface
pub const SCHEMA: u32 = 2;

/// What `nox --json …` writes to stdout
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(bound(deserialize = "T: Deserialize<'de>"))]
pub struct Reply<T> {
    pub schema: u32,
    /// The subcommand words without arguments, e.g. `usb attach`
    pub command: String,
    /// No error (the exit code is 0)
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<T>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<Error>,
}

impl<T> Reply<T> {
    pub fn new(command: impl Into<String>, data: Option<T>, error: Option<Error>) -> Self {
        Reply {
            schema: SCHEMA,
            command: command.into(),
            ok: error.is_none(),
            data,
            error,
        }
    }

    /// The process exit code that goes with this reply
    pub fn exit_code(&self) -> u8 {
        self.error.as_ref().map_or(0, |e| e.kind.exit_code())
    }
}

/// Why a command did not (fully) succeed
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Error {
    pub kind: ErrorKind,
    /// For people: one line, no `nox:` prefix
    pub message: String,
}

impl Error {
    pub fn new(kind: ErrorKind, message: impl Into<String>) -> Self {
        Error {
            kind,
            message: message.into(),
        }
    }
}

/// The error classes and their exit codes. Every nox command maps its
/// failures to one of these; a reader decides by the kind, the message is
/// for people.
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[serde(rename_all = "kebab-case")]
pub enum ErrorKind {
    /// The work itself failed (a step, a check, a transfer): 1
    Failed,
    /// Wrong arguments, or `--json` for a command without JSON output: 2
    Usage,
    /// Unknown VM, device, generation, file: 3
    NotFound,
    /// The policy forbids it (registry allowedOwners, clipboard rule, not
    /// disposable, not a lab target): 4
    Denied,
    /// Not in the state it needs (VM not running, device attached
    /// elsewhere, file exists): 5
    Conflict,
    /// A domain or service does not answer (sys-usb, a VM's rpc, a relay): 6
    Unavailable,
    /// This machine lacks the feature or program (no lab bridge, no
    /// sys-print, a tool not on PATH): 127
    Missing,
    /// The user said no or pressed Ctrl+C: 130
    Cancelled,
}

impl ErrorKind {
    pub const ALL: [ErrorKind; 8] = [
        ErrorKind::Failed,
        ErrorKind::Usage,
        ErrorKind::NotFound,
        ErrorKind::Denied,
        ErrorKind::Conflict,
        ErrorKind::Unavailable,
        ErrorKind::Missing,
        ErrorKind::Cancelled,
    ];

    pub const fn exit_code(self) -> u8 {
        match self {
            ErrorKind::Failed => 1,
            ErrorKind::Usage => 2,
            ErrorKind::NotFound => 3,
            ErrorKind::Denied => 4,
            ErrorKind::Conflict => 5,
            ErrorKind::Unavailable => 6,
            ErrorKind::Missing => 127,
            ErrorKind::Cancelled => 130,
        }
    }

    /// The kind of an exit code (None for 0); unknown codes are `Failed`
    pub fn from_exit_code(code: u8) -> Option<ErrorKind> {
        match code {
            0 => None,
            c => Some(
                Self::ALL
                    .into_iter()
                    .find(|k| k.exit_code() == c)
                    .unwrap_or(ErrorKind::Failed),
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exit_codes_unique_and_round_trip() {
        let mut seen = std::collections::HashSet::new();
        for k in ErrorKind::ALL {
            assert!(seen.insert(k.exit_code()), "{k:?}");
            assert_eq!(ErrorKind::from_exit_code(k.exit_code()), Some(k));
        }
        assert_eq!(ErrorKind::from_exit_code(0), None);
        assert_eq!(ErrorKind::from_exit_code(42), Some(ErrorKind::Failed));
    }

    #[test]
    fn reply_shape() {
        let ok: Reply<vm::Mic> = Reply::new("mic status", Some(vm::Mic { on: true }), None);
        assert_eq!(
            serde_json::to_string(&ok).unwrap(),
            r#"{"schema":2,"command":"mic status","ok":true,"data":{"on":true}}"#
        );
        assert_eq!(ok.exit_code(), 0);
        let bad: Reply<vm::Mic> = Reply::new(
            "usb attach",
            None,
            Some(Error::new(ErrorKind::Conflict, "chat is not running")),
        );
        let text = serde_json::to_string(&bad).unwrap();
        assert_eq!(
            text,
            r#"{"schema":2,"command":"usb attach","ok":false,"error":{"kind":"conflict","message":"chat is not running"}}"#
        );
        assert_eq!(bad.exit_code(), 5);
        let back: Reply<vm::Mic> = serde_json::from_str(&text).unwrap();
        assert_eq!(back, bad);
        // Readers ignore fields they do not know
        let newer: Reply<vm::Mic> = serde_json::from_str(
            r#"{"schema":2,"command":"mic status","ok":true,"data":{"on":false,"since":3},"extra":1}"#,
        )
        .unwrap();
        assert_eq!(newer.data, Some(vm::Mic { on: false }));
    }
}
