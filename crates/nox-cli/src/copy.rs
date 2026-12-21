//! `nox copy [-m] [-n] [--max <bytes>] [<from-vm>] <to-vm> <path>…`: copy
//! files to a VM (~/Incoming/<source> there), from dom0 or out of another
//! VM, through the broker's dom0 socket so the policy applies (dom0's own
//! request: no question unless `warn`). Port of nox-copy. `nox-pack` (both
//! sides, nixos/modules/rpc.nix) counts and packs; a guest's files go
//! through its service `send` (`list`, `pack`, `remove`: the first line,
//! then each path NUL-terminated). The guests come from the registry
//! section `copy`.

use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::process::{Child, Command, ExitCode, Stdio};

use nox_api::transfer::CopyReport;
use nox_api::{Error, ErrorKind};
use serde::Deserialize;

use crate::out::{self, err, Outcome};
use crate::registry;

pub struct Req {
    pub move_: bool,
    pub dry_run: bool,
    pub max: Option<u64>,
    /// [FROM-VM] TO-VM PATH…
    pub args: Vec<OsString>,
}

/// Registry section `copy`
#[derive(Deserialize, Default)]
struct Section {
    /// Guests that take part in nox-rpc copies
    #[serde(default)]
    guests: Vec<String>,
}

/// The positional arguments, sorted out
#[derive(Debug, PartialEq)]
struct Split {
    from: Option<String>,
    to: String,
    paths: Vec<OsString>,
}

/// From a VM when there are at least three arguments and the first two are
/// guests; the target must be a guest. If the second is also a path in
/// dom0 (`local`), both readings exist: refused, `./name` is the file
fn split(
    args: &[OsString],
    guests: &[String],
    local: impl Fn(&OsStr) -> bool,
) -> Result<Split, Error> {
    let is_guest = |a: &OsString| a.to_str().is_some_and(|s| guests.iter().any(|g| g == s));
    let from = args.len() >= 3 && is_guest(&args[0]) && is_guest(&args[1]);
    if from && local(&args[1]) {
        let (a, b) = (args[0].to_string_lossy(), args[1].to_string_lossy());
        return Err(err(
            ErrorKind::Usage,
            format!(
                "ambiguous: {b} is a VM and a path here; to copy from {a} to {b} \
                 run it where no {b} exists, for the file {b} in dom0 write ./{b}"
            ),
        ));
    }
    let rest = &args[usize::from(from)..];
    let (to, paths) = rest
        .split_first()
        .ok_or_else(|| err(ErrorKind::Usage, "need a target VM and paths"))?;
    if !is_guest(to) {
        return Err(err(
            ErrorKind::NotFound,
            format!("{}: no such VM", to.to_string_lossy()),
        ));
    }
    Ok(Split {
        from: from.then(|| args[0].to_string_lossy().into_owned()),
        to: to.to_string_lossy().into_owned(),
        paths: paths.to_vec(),
    })
}

/// A request to a guest's `send`: the mode as the first line, then each
/// path NUL-terminated
fn request(mode: &str, paths: &[OsString]) -> Vec<u8> {
    let mut r = format!("{mode}\n").into_bytes();
    for p in paths {
        r.extend_from_slice(p.as_bytes());
        r.push(0);
    }
    r
}

/// `1.5K` / `10` (numfmt --to=iec, rounded up) back to bytes, rounded up.
/// numfmt follows LC_NUMERIC, so `1,5K` (de_DE) counts too
fn parse_iec(s: &str) -> Option<u64> {
    let (num, p) = match s.char_indices().last()? {
        (i, c) if "KMGTPE".contains(c) => (&s[..i], "KMGTPE".find(c)? as u32 + 1),
        _ => (s, 0),
    };
    let (whole, frac) = num.split_once(['.', ',']).unwrap_or((num, "0"));
    let digits = |t: &str| !t.is_empty() && t.bytes().all(|b| b.is_ascii_digit());
    if !digits(whole) || frac.len() != 1 || !digits(frac) {
        return None;
    }
    let tenths = whole.parse::<u128>().ok()?.checked_mul(10)? + frac.parse::<u128>().ok()?;
    let bytes = tenths.checked_mul(1024u128.pow(p))?.div_ceil(10);
    u64::try_from(bytes).ok()
}

/// (entries, bytes) of nox-pack's `-l` line: `<n> entries, <iec>B: <names>`.
/// The bytes are the iec figure rounded up, not exact.
fn parse_summary(summary: &str) -> Option<(u64, u64)> {
    let (entries, rest) = summary.split_once(" entries, ")?;
    let (size, _) = rest.split_once("B:")?;
    if entries.is_empty() || !entries.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some((entries.parse().ok()?, parse_iec(size)?))
}

/// A process's text output as `$(…)` gives it: no trailing newlines
fn text(bytes: &[u8]) -> String {
    out::untrusted(String::from_utf8_lossy(bytes).trim_end_matches('\n'))
}

fn spawn_err(prog: &str, e: std::io::Error) -> Error {
    err(ErrorKind::Missing, format!("cannot run {prog}: {e}"))
}

/// `nox-rpc --dom0 send <from>` with `input`, stdout piped, stderr as
/// asked; the input is written from a thread
fn spawn_send(from: &str, input: Vec<u8>, stderr: Stdio) -> Result<Child, Error> {
    let mut child = Command::new("nox-rpc")
        .args(["--dom0", "send", from])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(stderr)
        .spawn()
        .map_err(|e| spawn_err("nox-rpc", e))?;
    let mut stdin = child.stdin.take().expect("piped");
    std::thread::spawn(move || {
        let _ = crate::sys::write_child(&mut stdin, &input);
    });
    Ok(child)
}

/// Stdout and stderr together (`2>&1`) of a finished send, and whether it
/// exited 0
fn send_text(from: &str, input: Vec<u8>) -> Result<(String, bool), Error> {
    let o = spawn_send(from, input, Stdio::piped())?
        .wait_with_output()
        .map_err(|e| spawn_err("nox-rpc", e))?;
    let mut all = o.stdout;
    all.extend_from_slice(&o.stderr);
    Ok((text(&all), o.status.success()))
}

/// What would be sent. From a guest this also checks its paths first, so
/// its error ("outside the home", "not found") shows instead of a broken
/// copy.
fn summary(from: Option<&str>, paths: &[OsString]) -> Result<String, Error> {
    match from {
        None => {
            let o = Command::new("nox-pack")
                .arg("-l")
                .args(paths)
                .stderr(Stdio::piped())
                .output()
                .map_err(|e| spawn_err("nox-pack", e))?;
            if o.status.success() {
                Ok(text(&o.stdout))
            } else {
                let msg = text(&o.stderr);
                Err(err(
                    ErrorKind::Failed,
                    if msg.is_empty() {
                        "nox-pack failed".into()
                    } else {
                        msg
                    },
                ))
            }
        }
        Some(from) => {
            let (s, _) = send_text(from, request("list", paths))?;
            if s.contains(" entries, ") {
                Ok(s)
            } else {
                let s = if s.is_empty() { "no answer" } else { &s };
                Err(err(ErrorKind::Failed, format!("{from}: {s}")))
            }
        }
    }
}

/// Packs (dom0's paths or the guest's through `send`) into the broker's
/// `copy`; its answer, and whether the packer exited 0 (tar skips files it
/// cannot read and still writes a whole archive)
fn transfer(split: &Split, max: Option<u64>) -> Result<(String, bool), Error> {
    let mut pack = match &split.from {
        None => Command::new("nox-pack")
            .args(&split.paths)
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| spawn_err("nox-pack", e))?,
        Some(from) => spawn_send(from, request("pack", &split.paths), Stdio::inherit())?,
    };
    let mut broker = Command::new("nox-rpc");
    broker.args(["--broker", "copy", &split.to]);
    if let Some(from) = &split.from {
        broker.arg(format!("as={from}"));
    }
    if let Some(m) = max {
        broker.arg(format!("max={m}"));
    }
    let broker = broker
        .stdin(Stdio::from(pack.stdout.take().expect("piped")))
        .stdout(Stdio::piped())
        .spawn();
    let answer = match broker {
        Ok(b) => b.wait_with_output().map(|o| text(&o.stdout)),
        Err(e) => {
            let _ = pack.kill();
            let _ = pack.wait();
            return Err(spawn_err("nox-rpc", e));
        }
    };
    let packed = pack.wait().is_ok_and(|s| s.success());
    answer
        .map(|a| (a, packed))
        .map_err(|e| spawn_err("nox-rpc", e))
}

/// `rm -rf`: files, symlinks and directory trees; missing paths are fine.
/// Trailing slashes go first (as in nox-pack): `link/` would make lstat
/// and remove_dir_all follow a symlink into the tree it points to
fn remove_all(paths: &[OsString]) -> std::io::Result<()> {
    for p in paths {
        let b = p.as_bytes();
        // Only slashes (`/`): never, like rm's --preserve-root
        let Some(end) = b.iter().rposition(|&c| c != b'/') else {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "refusing to remove /",
            ));
        };
        let p = Path::new(OsStr::from_bytes(&b[..=end]));
        match std::fs::symlink_metadata(p) {
            Ok(m) if m.is_dir() => std::fs::remove_dir_all(p)?,
            Ok(_) => std::fs::remove_file(p)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// The outcome and the line the text mode prints
fn run(req: &Req) -> (Outcome<CopyReport>, String) {
    match run_inner(req) {
        Ok((o, line)) => (o, line),
        Err(e) => (Outcome::from(Err(e)), String::new()),
    }
}

fn run_inner(req: &Req) -> Result<(Outcome<CopyReport>, String), Error> {
    let guests = registry::section::<Section>("copy")
        .map_err(|e| err(ErrorKind::Failed, format!("{e:#}")))?
        .guests;
    let split = split(&req.args, &guests, |p| Path::new(p).exists())?;
    let summary = summary(split.from.as_deref(), &split.paths)?;
    let (entries, bytes) = parse_summary(&summary)
        .ok_or_else(|| err(ErrorKind::Failed, format!("unexpected summary: {summary}")))?;
    let mut report = CopyReport {
        from: split.from.clone(),
        to: split.to.clone(),
        paths: split
            .paths
            .iter()
            .map(|p| p.to_string_lossy().into_owned())
            .collect(),
        entries,
        bytes,
        sent: false,
        answer: None,
        moved: false,
    };
    if req.dry_run {
        return Ok((
            Outcome::ok(report),
            format!("{summary} -> {} (nothing sent)", split.to),
        ));
    }
    let (answer, packed) = transfer(&split, req.max)?;
    if !answer.starts_with("ok") {
        let msg = if answer.is_empty() {
            "no answer from the broker".into()
        } else {
            answer
        };
        return Err(err(ErrorKind::Failed, msg));
    }
    if !packed {
        return Err(err(
            ErrorKind::Failed,
            format!("{answer}, but packing failed: not everything was sent, nothing removed"),
        ));
    }
    report.sent = true;
    report.answer = Some(answer.clone());
    // "ok-partial: …": the target dropped links or special files
    if req.move_ && !answer.starts_with("ok:") {
        let msg = "the target did not keep everything; nothing removed";
        return Ok((Outcome::partial(report, ErrorKind::Failed, msg), answer));
    }
    if req.move_ {
        let removed = match &split.from {
            None => remove_all(&split.paths).map_err(|e| format!("cannot remove the sources: {e}")),
            Some(from) => match send_text(from, request("remove", &split.paths)) {
                Ok((t, true)) => {
                    out::say(&t);
                    Ok(())
                }
                Ok((t, false)) => Err(format!("removing the sources in {from} failed: {t}")),
                Err(e) => Err(e.message),
            },
        };
        match removed {
            Ok(()) => report.moved = true,
            Err(msg) => {
                return Ok((Outcome::partial(report, ErrorKind::Failed, msg), answer));
            }
        }
    }
    Ok((Outcome::ok(report), answer))
}

pub fn main(req: Req) -> ExitCode {
    let (o, line) = run(&req);
    let line = &line;
    out::finish("copy", o, |_| println!("{line}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::ffi::OsStringExt;

    fn os(v: &[&str]) -> Vec<OsString> {
        v.iter().map(OsString::from).collect()
    }
    fn guests() -> Vec<String> {
        ["a", "b", "c"].map(String::from).to_vec()
    }

    #[test]
    fn from_dom0() {
        let s = split(&os(&["a", "x", "y"]), &guests(), |_| false).unwrap();
        assert_eq!(s.from, None);
        assert_eq!(s.to, "a");
        assert_eq!(s.paths, os(&["x", "y"]));
        // two arguments: the first is the target even if both are guests
        let s = split(&os(&["a", "b"]), &guests(), |_| false).unwrap();
        assert_eq!((s.from, s.to, s.paths), (None, "a".into(), os(&["b"])));
    }

    #[test]
    fn from_a_vm() {
        let s = split(&os(&["a", "b", "docs"]), &guests(), |_| false).unwrap();
        assert_eq!(s.from.as_deref(), Some("a"));
        assert_eq!(s.to, "b");
        assert_eq!(s.paths, os(&["docs"]));
        // second not a guest: dom0's files, target a
        let s = split(&os(&["a", "x", "y"]), &guests(), |_| false).unwrap();
        assert_eq!(s.from, None);
        // first not a guest: target is not one
        let e = split(&os(&["x", "a", "y"]), &guests(), |_| false).unwrap_err();
        assert_eq!(e.kind, ErrorKind::NotFound);
        assert_eq!(e.message, "x: no such VM");
    }

    #[test]
    fn dom0_path_named_like_a_vm() {
        // both readings exist: refused
        let e = split(&os(&["a", "b", "x"]), &guests(), |p| p == "b").unwrap_err();
        assert_eq!(e.kind, ErrorKind::Usage);
        assert!(e.message.contains("ambiguous"), "{}", e.message);
        // ./b is not a guest name: dom0's file, target a
        let s = split(&os(&["a", "./b", "x"]), &guests(), |p| p == "b").unwrap();
        assert_eq!(
            (s.from, s.to, s.paths),
            (None, "a".into(), os(&["./b", "x"]))
        );
        // no such path in dom0: from a to b
        let s = split(&os(&["a", "b", "x"]), &guests(), |_| false).unwrap();
        assert_eq!(s.from.as_deref(), Some("a"));
        // only two arguments are never "from"
        assert!(split(&os(&["a", "b"]), &guests(), |_| true).is_ok());
    }

    #[test]
    fn unknown_target() {
        let e = split(&os(&["nope", "f"]), &guests(), |_| false).unwrap_err();
        assert_eq!(e.kind, ErrorKind::NotFound);
        let e = split(&os(&["a", "f"]), &[], |_| false).unwrap_err();
        assert_eq!(e.kind, ErrorKind::NotFound);
    }

    #[test]
    fn requests() {
        let p = vec![OsString::from("a b"), OsString::from_vec(vec![0xff, b'x'])];
        assert_eq!(request("list", &p), b"list\na b\0\xffx\0".to_vec());
        assert_eq!(request("remove", &[]), b"remove\n".to_vec());
    }

    #[test]
    fn iec_back_to_bytes() {
        assert_eq!(parse_iec("0"), Some(0));
        assert_eq!(parse_iec("1023"), Some(1023));
        assert_eq!(parse_iec("1.0K"), Some(1024));
        assert_eq!(parse_iec("1.5K"), Some(1536));
        assert_eq!(parse_iec("10K"), Some(10240));
        assert_eq!(parse_iec("1.1M"), Some(1_153_434));
        assert_eq!(parse_iec("1,5K"), Some(1536));
        assert_eq!(parse_iec("16E"), None);
        for bad in ["", "K", "1.55K", "x", "1..0K", "-1", ".5K", "1.K"] {
            assert_eq!(parse_iec(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn summaries() {
        assert_eq!(parse_summary("3 entries, 1.5KB: a b c"), Some((3, 1536)));
        assert_eq!(parse_summary("1 entries, 0B: x"), Some((1, 0)));
        assert_eq!(parse_summary("3 entries, 1,5KB: a b c"), Some((3, 1536)));
        assert_eq!(parse_summary("12 entries, 700B: a …"), Some((12, 700)));
        assert_eq!(parse_summary("error: x not found"), None);
        assert_eq!(parse_summary("x entries, 1B: a"), None);
        assert_eq!(parse_summary("1 entries, many: a"), None);
        assert_eq!(parse_summary("1 entries, 3"), None);
    }

    #[test]
    fn texts() {
        assert_eq!(text(b"ok: x\n\n"), "ok: x");
        assert_eq!(text(b"a\x1b[2Jb\nc"), "a?[2Jb\nc");
    }

    #[test]
    fn removal() {
        let dir = std::env::temp_dir().join(format!("nox-copy-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("t/sub")).unwrap();
        std::fs::write(dir.join("t/sub/f"), "x").unwrap();
        std::fs::write(dir.join("file"), "x").unwrap();
        std::os::unix::fs::symlink("/nonexistent", dir.join("link")).unwrap();
        let paths = vec![
            dir.join("t").into_os_string(),
            dir.join("file").into_os_string(),
            dir.join("link").into_os_string(),
            dir.join("missing").into_os_string(),
        ];
        remove_all(&paths).unwrap();
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        // `dlink/`: only the symlink goes, the tree it points to stays
        std::fs::create_dir_all(dir.join("keep")).unwrap();
        std::fs::write(dir.join("keep/f"), "x").unwrap();
        std::os::unix::fs::symlink(dir.join("keep"), dir.join("dlink")).unwrap();
        let mut slash = dir.join("dlink").into_os_string();
        slash.push("/");
        remove_all(&[slash]).unwrap();
        assert!(dir.join("keep/f").exists());
        assert!(std::fs::symlink_metadata(dir.join("dlink")).is_err());
        std::fs::remove_dir_all(dir.join("keep")).unwrap();
        std::fs::remove_dir(&dir).unwrap();
    }
}
