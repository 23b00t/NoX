//! `nox test` (nox.dev.e2e): the end-to-end checks' result, as nox-test
//! writes it (nixos/development/e2e/nox-test.sh, `--json`)

use serde::{Deserialize, Serialize};

/// One run; `nox test --list` instead has a [`ScenarioInfo`] list as data
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Run {
    /// No step failed
    pub ok: bool,
    pub ms: u64,
    /// Logs, screenshots, results.tsv
    pub run_dir: String,
    pub scenarios: Vec<Scenario>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Scenario {
    pub name: String,
    pub stat: Stat,
    pub ms: u64,
    pub steps: Vec<Step>,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Step {
    pub name: String,
    pub stat: Stat,
    pub ms: u64,
    /// The last lines of the step's log
    #[serde(default)]
    pub detail: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Stat {
    Pass,
    Fail,
    /// Cannot run here (no test VMs configured, …)
    Skip,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct ScenarioInfo {
    pub name: String,
    pub description: String,
}
