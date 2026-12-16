//! `nox --json test`: runs nox-test with `--json` as a child and puts its
//! object into the reply (without --json the CLI execs nox-test)

use std::ffi::OsString;
use std::process::{Command, ExitCode, Stdio};

use nox_api::{test, Error, ErrorKind};
use serde::de::DeserializeOwned;

use crate::out::{self, err, Outcome};

/// nox-test's JSON on stdout; its messages stay on stderr
fn run<T: DeserializeOwned>(args: &[OsString]) -> Result<T, Error> {
    let o = Command::new("nox-test")
        .args(args)
        .stdin(Stdio::null())
        .stderr(Stdio::inherit())
        .output()
        .map_err(|e| {
            let kind = if e.kind() == std::io::ErrorKind::NotFound {
                ErrorKind::Missing
            } else {
                ErrorKind::Failed
            };
            err(kind, format!("nox-test: {e} (nox.dev.e2e)"))
        })?;
    if o.status.code() == Some(2) {
        return Err(err(ErrorKind::Usage, "nox-test refused the arguments"));
    }
    serde_json::from_slice(&o.stdout).map_err(|e| {
        err(
            ErrorKind::Failed,
            format!("nox-test gave no result ({}): {e}", o.status),
        )
    })
}

/// The reply's outcome of a run: a failed scenario makes it `Failed`
fn outcome(r: Result<test::Run, Error>) -> Outcome<test::Run> {
    match r {
        Ok(run) if run.ok => Outcome::ok(run),
        Ok(run) => {
            let failed: Vec<&str> = run
                .scenarios
                .iter()
                .filter(|s| s.stat == test::Stat::Fail)
                .map(|s| s.name.as_str())
                .collect();
            let message = format!("failed: {}", failed.join(", "));
            Outcome::partial(run, ErrorKind::Failed, message)
        }
        Err(e) => Outcome {
            data: None,
            error: Some(e),
        },
    }
}

/// `args` are nox-test's, with `--json`
pub fn json(args: &[OsString], list: bool) -> ExitCode {
    if list {
        out::finish_quiet("test", run::<Vec<test::ScenarioInfo>>(args).into())
    } else {
        out::finish_quiet("test", outcome(run(args)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // nox-test.sh's summary, as its jq writes it
    const FAILED: &str = r#"{"ok":false,"ms":5321,"runDir":"/home/u/.local/state/nox-test/x",
      "scenarios":[{"name":"vm-lifecycle","stat":"pass","ms":4000,"steps":[{"name":"rpc ping a","stat":"pass","ms":12,"detail":""}]},
                   {"name":"copy","stat":"fail","ms":1300,"steps":[{"name":"-","stat":"fail","ms":0,"detail":"scenario aborted (rc=1)"}]},
                   {"name":"webcam","stat":"skip","ms":1,"steps":[{"name":"-","stat":"skip","ms":0,"detail":"no webcam"}]}]}"#;

    #[test]
    fn failed_run_is_failed_with_data() {
        let run: test::Run = serde_json::from_str(FAILED).unwrap();
        let o = outcome(Ok(run.clone()));
        assert_eq!(o.data, Some(run));
        let e = o.error.unwrap();
        assert_eq!(e.kind, ErrorKind::Failed);
        assert_eq!(e.message, "failed: copy");
    }

    #[test]
    fn passed_run_is_ok() {
        let mut run: test::Run = serde_json::from_str(FAILED).unwrap();
        run.ok = true;
        run.scenarios.retain(|s| s.stat != test::Stat::Fail);
        assert_eq!(outcome(Ok(run)).error, None);
    }

    #[test]
    fn list_shape() {
        let l: Vec<test::ScenarioInfo> =
            serde_json::from_str(r#"[{"name":"vm-lifecycle","description":"start, ping, stop"}]"#)
                .unwrap();
        assert_eq!(l[0].name, "vm-lifecycle");
    }
}
