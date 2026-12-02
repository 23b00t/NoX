//! `nox backup list|disks|prune -n|close`

use serde::{Deserialize, Serialize};

/// A disk of one stored generation. The sizes of `nox backup list` come as
/// disp-backup prints them (SI units, e.g. `1.2 GB`: the compressed file)
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct StoredDisk {
    pub name: String,
    pub size: String,
}

/// One generation of a target on the backup disk
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Generation {
    /// `YYYY-MM-DD_HHMMSS`
    pub generation: String,
    /// The newest one of its target
    pub newest: bool,
    pub disks: Vec<StoredDisk>,
}

/// The generations of one target, oldest first
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct TargetGenerations {
    pub name: String,
    pub generations: Vec<Generation>,
}

/// `nox backup list`: what the backup disk holds, and its free space
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct BackupList {
    pub targets: Vec<TargetGenerations>,
    /// Free and total space of the backup disk, as printed (`12.3 GB`)
    #[serde(default)]
    pub free: Option<String>,
    #[serde(default)]
    pub size: Option<String>,
}

/// One disk of a target (`nox backup disks`), sizes in bytes
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct DiskInfo {
    pub name: String,
    /// False: not created yet (used and size are 0)
    pub exists: bool,
    /// Bytes of data (holes not counted): what a backup reads
    pub used: u64,
    /// Size of the volume (for dom0's and the builder's: the same as `used`)
    pub size: u64,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct TargetDisks {
    pub name: String,
    pub disks: Vec<DiskInfo>,
}

/// `nox backup disks`: the disks of the targets asked for
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct BackupDisks {
    pub targets: Vec<TargetDisks>,
    /// Sum of `used` over all disks
    pub total_used: u64,
}

/// The generations a prune deletes (or would) of one target
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct PruneTarget {
    pub name: String,
    pub generations: Vec<String>,
}

/// `nox backup prune -n`: the plan, nothing is deleted
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct BackupPrune {
    pub dry_run: bool,
    /// Only targets with something to delete; empty: nothing to delete
    pub targets: Vec<PruneTarget>,
}

/// `nox backup close`
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BackupClose {
    /// disp-backup was running (false: there was nothing to close)
    pub was_open: bool,
    /// The disk was unmounted and locked cleanly (false: disp-backup was
    /// stopped anyway, check the disk)
    pub clean: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn field_names() {
        let v = serde_json::to_value(BackupDisks {
            targets: vec![TargetDisks {
                name: "chat".into(),
                disks: vec![DiskInfo {
                    name: "home".into(),
                    exists: true,
                    used: 5,
                    size: 9,
                }],
            }],
            total_used: 5,
        })
        .unwrap();
        assert_eq!(v["totalUsed"], 5);
        assert_eq!(v["targets"][0]["disks"][0]["exists"], true);
        let p = serde_json::to_value(BackupPrune::default()).unwrap();
        assert_eq!(p["dryRun"], false);
        let c = serde_json::to_value(BackupClose {
            was_open: true,
            clean: false,
        })
        .unwrap();
        assert_eq!(c["wasOpen"], true);
        assert_eq!(c["clean"], false);
    }

    #[test]
    fn list_round_trip() {
        let l = BackupList {
            targets: vec![TargetGenerations {
                name: "chat".into(),
                generations: vec![Generation {
                    generation: "2026-11-01_120000".into(),
                    newest: true,
                    disks: vec![StoredDisk {
                        name: "home".into(),
                        size: "1.2 GB".into(),
                    }],
                }],
            }],
            free: Some("10.0 GB".into()),
            size: None,
        };
        let back: BackupList = serde_json::from_str(&serde_json::to_string(&l).unwrap()).unwrap();
        assert_eq!(back, l);
    }
}
