//! `nox rollback …`, `nox gc`

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum EntryKind {
    /// A system generation (`generation` is set)
    Generation,
    /// The running system, activated without a generation
    /// (switch-to-configuration test)
    Unlisted,
    /// The VM's mark
    Mark,
}

/// One runner a VM can run from (`nox rollback <vm>`)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RollbackEntry {
    pub kind: EntryKind,
    #[serde(default)]
    pub generation: Option<u32>,
    /// Modification time of the generation link / mark (Unix seconds)
    pub time: u64,
    /// The runner's store path
    pub runner: String,
    /// The running system's runner
    pub running_system: bool,
    /// The VM's `current` (what it starts from)
    pub current: bool,
    pub mark: bool,
}

/// `nox rollback <vm>`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct RollbackList {
    pub vm: String,
    pub entries: Vec<RollbackEntry>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum RollbackChangeKind {
    /// `--gen n|mark`
    RolledBack,
    /// `--mark`
    Marked,
    /// `--unmark`
    Unmarked,
    /// `--unmark` without a mark: nothing done
    NoMark,
    /// `--reset`
    Reset,
}

/// `nox rollback <vm> --gen|--mark|--unmark|--reset`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct RollbackChange {
    pub vm: String,
    pub change: RollbackChangeKind,
    /// `--gen`: the generation number or `mark`
    #[serde(default)]
    pub generation: Option<String>,
    /// The runner it now starts from / the marked runner
    #[serde(default)]
    pub runner: Option<String>,
    /// The VM was restarted
    pub restarted: bool,
}

/// `nox gc [--keep n] [-n]`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct GcReport {
    /// All system generations before, oldest first
    pub generations: Vec<u32>,
    /// The ones deleted (with -n: that would be)
    pub deleted: Vec<u32>,
    pub keep: u32,
    pub dry_run: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn absent_options_are_null() {
        let e = RollbackEntry {
            kind: EntryKind::Mark,
            generation: None,
            time: 1,
            runner: "/nix/store/x".into(),
            running_system: false,
            current: false,
            mark: true,
        };
        let v = serde_json::to_value(&e).unwrap();
        assert_eq!(v["generation"], serde_json::Value::Null);
        let back: RollbackEntry = serde_json::from_value(v).unwrap();
        assert_eq!(back, e);
    }
}
