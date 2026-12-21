//! `nox pull <vm> [<file>]`: one-time copy from a NixOS VM's ~/outbox into
//! dom0 (~/Incoming/<vm>/, never run, no exec bit), as vm-pull did. dom0
//! asks first; the VM's fixed service `pull` (vms/modules/vchan-relay.nix)
//! lists and sends. Its answers are untrusted: names are checked, control
//! characters dropped. The data comes from the registry `domains`.

use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, Read, Write};
use std::os::unix::fs::{FileTypeExt, OpenOptionsExt};
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitCode, Stdio};

use nox_api::transfer::{Outbox, OutboxFile, Pulled};
use nox_api::{Error, ErrorKind};

use crate::out::{self, err, Outcome};
use crate::registry::{self, Domain};
use crate::rpc;

/// A file name the VM may offer: no slash, no leading dot, no control
/// characters (`^[A-Za-z0-9_+-][A-Za-z0-9._+-]*$`)
pub fn valid_name(name: &str) -> bool {
    let mut b = name.bytes();
    let ok_first = |c: u8| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'+' | b'-');
    b.next().is_some_and(ok_first) && b.all(|c| ok_first(c) || c == b'.')
}

/// The valid `name<TAB>size` lines of a list answer
pub fn parse_outbox(answer: &str) -> Vec<OutboxFile> {
    answer
        .lines()
        .filter_map(|l| {
            let (name, size) = l.split_once('\t')?;
            if !valid_name(name) || size.is_empty() || !size.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            Some(OutboxFile {
                name: name.to_string(),
                size: size.parse().ok()?,
            })
        })
        .collect()
}

/// `numfmt --to=iec`: 1024 steps, K M G T P E, rounded up, one decimal
/// below 10 (1023, 1.0K, 1.5K, 10K); `.` as the decimal point (C locale)
pub fn iec(n: u64) -> String {
    let mut p = 0usize;
    let mut d: u128 = 1;
    while p < 6 && u128::from(n) >= d * 1024 {
        d *= 1024;
        p += 1;
    }
    if p == 0 {
        return n.to_string();
    }
    let n = u128::from(n);
    let (mut whole, mut tenths) = if n < 10 * d {
        let t = (n * 10).div_ceil(d);
        (t / 10, Some(t % 10))
    } else {
        (n.div_ceil(d), None)
    };
    // Rounding up reached the next unit (1048575 -> 1.0M)
    if whole == 1024 && p < 6 {
        p += 1;
        whole = 1;
        tenths = Some(0);
    }
    let unit = "KMGTPE".as_bytes()[p - 1] as char;
    match tenths {
        Some(t) if whole < 10 => format!("{whole}.{t}{unit}"),
        _ => format!("{whole}{unit}"),
    }
}

/// The size of an `ok <bytes>` header, or the header made printable
pub fn parse_header(raw: &[u8]) -> Result<u64, String> {
    let text = String::from_utf8_lossy(raw);
    let text = text.trim_end_matches('\n');
    text.strip_prefix("ok ")
        .filter(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|n| n.parse().ok())
        .ok_or_else(|| out::untrusted_line(text))
}

fn resolve(key: &str) -> Result<Domain, Error> {
    let domains = registry::domains().map_err(|e| err(ErrorKind::Failed, format!("{e:#}")))?;
    match registry::find(&domains, key) {
        Some(d) if !d.image => Ok(d.clone()),
        _ => Err(err(ErrorKind::NotFound, format!("unknown VM: {key}"))),
    }
}

fn require_running(vm: &str) -> Result<(), Error> {
    let sock = format!("/run/nox-relay/{vm}-rpc-in.sock");
    if fs::metadata(sock).is_ok_and(|m| m.file_type().is_socket()) {
        Ok(())
    } else {
        Err(err(ErrorKind::Conflict, format!("{vm} is not running")))
    }
}

fn list(key: &str) -> Result<Outbox, Error> {
    let vm = resolve(key)?.name;
    require_running(&vm)?;
    let answer = rpc::call("pull", &vm, b"list\n", 20)
        .ok_or_else(|| err(ErrorKind::Unavailable, format!("{vm} does not answer")))?;
    Ok(Outbox {
        vm,
        files: parse_outbox(&String::from_utf8_lossy(&answer)),
    })
}

/// One byte at a time up to the newline: nothing of the stream behind the
/// header may be consumed, zstd reads it from the same pipe
fn read_header(r: &mut impl Read) -> Option<Vec<u8>> {
    let mut line = Vec::new();
    let mut b = [0u8; 1];
    while line.len() < 4096 {
        match r.read(&mut b) {
            Ok(1) if b[0] == b'\n' => return Some(line),
            Ok(1) => line.push(b[0]),
            _ => break,
        }
    }
    (!line.is_empty()).then_some(line)
}

/// y/N on the terminal (not stdin: a pipe may feed that)
fn ask(question: &str) -> Result<bool, Error> {
    print!("{question}");
    let _ = std::io::stdout().flush();
    let tty = File::open("/dev/tty").map_err(|e| {
        err(
            ErrorKind::Failed,
            format!("cannot read the answer from /dev/tty: {e}"),
        )
    })?;
    let mut line = String::new();
    // EOF counts as no
    let _ = std::io::BufReader::new(tty).read_line(&mut line);
    Ok(out::is_yes(line.trim_end_matches('\n')))
}

extern "C" {
    fn setrlimit(resource: i32, rlim: *const [u64; 2]) -> i32;
}

/// The child may not write a file beyond `bytes` (RLIMIT_FSIZE: it gets
/// SIGXFSZ at the first byte past it). Enforces the announced size while
/// the data streams in and keeps the output a plain file, so zstd --sparse
/// still works.
fn limit_file_size(cmd: &mut Command, bytes: u64) {
    use std::os::unix::process::CommandExt;
    const RLIMIT_FSIZE: i32 = 1;
    // SAFETY: only setrlimit runs between fork and exec (async-signal-safe)
    unsafe {
        cmd.pre_exec(move || {
            let lim = [bytes, bytes];
            if setrlimit(RLIMIT_FSIZE, &lim) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
}

fn kill(mut child: Child) {
    let _ = child.kill();
    let _ = child.wait();
}

/// Header, question, transfer into `part`; returns the bytes written
fn transfer(vm: &str, name: &str, out: &Path, part: &Path, yes: bool) -> Result<u64, Error> {
    let mut child = Command::new("nox-rpc")
        .args(["--dom0", "pull", vm])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| err(ErrorKind::Missing, format!("cannot run nox-rpc: {e}")))?;
    let mut stdin = child.stdin.take().expect("piped");
    let _ = crate::sys::write_child(&mut stdin, format!("get {name}\n").as_bytes());
    drop(stdin);
    let mut stdout = child.stdout.take().expect("piped");
    let Some(hdr) = read_header(&mut stdout) else {
        kill(child);
        return Err(err(ErrorKind::Unavailable, format!("no answer from {vm}")));
    };
    let size = match parse_header(&hdr) {
        Ok(s) => s,
        Err(text) => {
            kill(child);
            return Err(err(ErrorKind::Failed, format!("{vm}: {text}")));
        }
    };
    if !yes {
        let q = format!(
            "Copy {name} ({}) from {vm} to {}? [y/N] ",
            iec(size),
            out.display()
        );
        match ask(&q) {
            Ok(true) => {}
            Ok(false) => {
                kill(child);
                return Err(err(ErrorKind::Cancelled, "aborted"));
            }
            Err(e) => {
                kill(child);
                return Err(e);
            }
        }
    }
    let _ = fs::remove_file(part);
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .open(part)
        .map_err(|e| {
            err(
                ErrorKind::Failed,
                format!("cannot create {}: {e}", part.display()),
            )
        })?;
    let mut zstd = Command::new("zstd");
    zstd
        // --sparse: zstd keeps the holes of disk images (kali.raw) even on
        // stdout, as `dd conv=sparse` did
        .args(["-d", "-q", "-c", "--sparse"])
        .stdin(Stdio::from(stdout))
        .stdout(Stdio::from(file));
    limit_file_size(&mut zstd, size);
    let zstd = zstd.status();
    let _ = child.wait();
    match zstd {
        Ok(s) if s.success() => {}
        Ok(s) if s.signal() == Some(25) => {
            return Err(err(
                ErrorKind::Failed,
                format!("{vm} sent more than the announced {size} bytes"),
            ));
        }
        Ok(_) => return Err(err(ErrorKind::Failed, "transfer failed")),
        Err(e) => return Err(err(ErrorKind::Missing, format!("cannot run zstd: {e}"))),
    }
    let got = fs::metadata(part).map_or(0, |m| m.len());
    if got != size {
        return Err(err(
            ErrorKind::Failed,
            format!("got {got} bytes, {vm} announced {size}"),
        ));
    }
    Ok(size)
}

fn get(key: &str, name: &str, yes: bool) -> Result<Pulled, Error> {
    let vm = resolve(key)?.name;
    require_running(&vm)?;
    if !valid_name(name) {
        return Err(err(
            ErrorKind::Usage,
            "bad file name (only letters, digits, ._+-)",
        ));
    }
    let home = std::env::var_os("HOME").ok_or_else(|| err(ErrorKind::Failed, "HOME is not set"))?;
    let dest = PathBuf::from(home).join("Incoming").join(&vm);
    let out = dest.join(name);
    let part = dest.join(format!("{name}.partial"));
    if fs::symlink_metadata(&out).is_ok() {
        return Err(err(
            ErrorKind::Conflict,
            format!("{} exists", out.display()),
        ));
    }
    fs::create_dir_all(&dest).map_err(|e| {
        err(
            ErrorKind::Failed,
            format!("cannot create {}: {e}", dest.display()),
        )
    })?;
    let size = match transfer(&vm, name, &out, &part, yes) {
        Ok(s) => s,
        Err(e) => {
            let _ = fs::remove_file(&part);
            return Err(e);
        }
    };
    // Hard link then unlink: fails if the target appeared meanwhile
    let linked = fs::hard_link(&part, &out);
    let _ = fs::remove_file(&part);
    linked.map_err(|e| {
        err(
            ErrorKind::Conflict,
            format!("cannot place {}: {e}", out.display()),
        )
    })?;
    Ok(Pulled {
        vm,
        file: name.to_string(),
        path: out.display().to_string(),
        size,
    })
}

pub fn main(vm: &str, file: Option<&str>, yes: bool) -> ExitCode {
    match file {
        None => out::finish("pull", list(vm).into(), |o: &Outbox| {
            for f in &o.files {
                println!("{}\t{}", iec(f.size), f.name);
            }
        }),
        Some(name) => {
            let o: Outcome<Pulled> = if out::json() && !yes {
                Outcome::fail(
                    ErrorKind::Usage,
                    "--json needs --yes (the question is on the terminal)",
                )
            } else {
                get(vm, name, yes).into()
            };
            out::finish("pull", o, |p| println!("{}", p.path))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        for ok in ["a", "report.pdf", "a-b_c+d.tar.gz", "_x", "+x", "-x", "1.2"] {
            assert!(valid_name(ok), "{ok}");
        }
        for bad in [
            "", ".hidden", "a/b", "../x", "a b", "a\nb", "ä", "a:b", "a\t1",
        ] {
            assert!(!valid_name(bad), "{bad:?}");
        }
    }

    #[test]
    fn outbox_lines() {
        let files = parse_outbox(
            "a.txt\t10\n.hid\t5\nb/c\t1\nd\tx\ne\t\nnotab\ng.zip\t1 2\nh-1\t0\nok\t99999999999999999999999\n",
        );
        let got: Vec<_> = files.iter().map(|f| (f.name.as_str(), f.size)).collect();
        assert_eq!(got, [("a.txt", 10), ("h-1", 0)]);
        assert!(parse_outbox("").is_empty());
    }

    #[test]
    fn iec_like_numfmt() {
        let cases = [
            (0, "0"),
            (1, "1"),
            (999, "999"),
            (1023, "1023"),
            (1024, "1.0K"),
            (1025, "1.1K"),
            (1536, "1.5K"),
            (10188, "10K"),
            (10189, "10K"),
            (10240, "10K"),
            (10241, "11K"),
            (102_400, "100K"),
            (1_048_575, "1.0M"),
            (1_048_576, "1.0M"),
            (1_100_000, "1.1M"),
            (1_073_741_823, "1.0G"),
            (1_073_741_824, "1.0G"),
            (i64::MAX as u64, "8.0E"),
            (u64::MAX, "16E"),
        ];
        for (n, want) in cases {
            assert_eq!(iec(n), want, "{n}");
        }
    }

    #[test]
    fn headers() {
        assert_eq!(parse_header(b"ok 123"), Ok(123));
        assert_eq!(parse_header(b"ok 0\n"), Ok(0));
        assert_eq!(parse_header(b"ok "), Err("ok ".into()));
        assert_eq!(parse_header(b"ok 1x"), Err("ok 1x".into()));
        assert_eq!(parse_header(b"ok -1"), Err("ok -1".into()));
        assert_eq!(
            parse_header(b"ok 99999999999999999999999"),
            Err("ok 99999999999999999999999".into())
        );
        assert_eq!(
            parse_header(b"error: no\x1b[2Jfile"),
            Err("error: no?[2Jfile".into())
        );
        assert_eq!(parse_header(b" ok 1"), Err(" ok 1".into()));
    }

    #[test]
    fn header_read_stops_at_newline() {
        let mut r: &[u8] = b"ok 5\nrest";
        assert_eq!(read_header(&mut r), Some(b"ok 5".to_vec()));
        assert_eq!(r, b"rest");
        let mut empty: &[u8] = b"";
        assert_eq!(read_header(&mut empty), None);
    }

    #[test]
    fn file_size_limit_stops_the_writer() {
        let dir = std::env::temp_dir().join(format!("nox-pull-limit-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("out");
        let run = |bytes: u64, count: u32| {
            let file = File::create(&path).unwrap();
            let mut c = Command::new("sh");
            c.args(["-c", &format!("head -c {count} /dev/zero")])
                .stdout(Stdio::from(file));
            limit_file_size(&mut c, bytes);
            c.status().unwrap()
        };
        assert!(run(1000, 1000).success());
        assert_eq!(fs::metadata(&path).unwrap().len(), 1000);
        // head dies of SIGXFSZ at the first byte past the limit
        let s = run(1000, 100_000);
        assert_eq!(s.signal(), Some(25));
        assert_eq!(fs::metadata(&path).unwrap().len(), 1000);
        let _ = fs::remove_dir_all(&dir);
    }
}
