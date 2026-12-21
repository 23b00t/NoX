//! A command's output: text for people, or with `--json` one
//! `nox_api::Reply` on stdout (crates/nox-api, README "Machine-readable
//! output"). Under `--json` stdout holds only the reply: progress lines
//! (`say`) and the stdout of the tools nox runs (`child_stdout`) go to
//! stderr instead.

use std::io::Write;
use std::os::fd::AsFd;
use std::process::{ExitCode, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

use nox_api::{Error, ErrorKind, Reply};
use serde::Serialize;

static JSON: AtomicBool = AtomicBool::new(false);

pub fn set_json(on: bool) {
    JSON.store(on, Ordering::Relaxed);
}

pub fn json() -> bool {
    JSON.load(Ordering::Relaxed)
}

/// What a command ends with: its data (also next to an error, e.g. the VMs
/// a restart did get to) and the error that ended it
#[derive(Debug, PartialEq)]
pub struct Outcome<T> {
    pub data: Option<T>,
    pub error: Option<Error>,
}

impl<T> Outcome<T> {
    pub fn ok(data: T) -> Self {
        Outcome {
            data: Some(data),
            error: None,
        }
    }

    pub fn fail(kind: ErrorKind, message: impl Into<String>) -> Self {
        Outcome {
            data: None,
            error: Some(Error::new(kind, message)),
        }
    }

    /// Data and an error (partial success)
    pub fn partial(data: T, kind: ErrorKind, message: impl Into<String>) -> Self {
        Outcome {
            data: Some(data),
            error: Some(Error::new(kind, message)),
        }
    }
}

impl<T> From<Result<T, Error>> for Outcome<T> {
    fn from(r: Result<T, Error>) -> Self {
        match r {
            Ok(d) => Outcome::ok(d),
            Err(e) => Outcome {
                data: None,
                error: Some(e),
            },
        }
    }
}

/// Shorthand for the commands' `Result<T, Error>`
pub fn err(kind: ErrorKind, message: impl Into<String>) -> Error {
    Error::new(kind, message)
}

/// Ends a command. --json: the reply on stdout. Text: `text` renders the
/// data (stdout), the error goes to stderr as `nox <command>: <message>`.
/// The exit code is the error kind's either way.
pub fn finish<T: Serialize>(command: &str, o: Outcome<T>, text: impl FnOnce(&T)) -> ExitCode {
    let reply = Reply::new(command, o.data, o.error);
    let code = reply.exit_code();
    if json() {
        let mut stdout = std::io::stdout().lock();
        match serde_json::to_writer(&mut stdout, &reply) {
            Ok(()) => {
                let _ = writeln!(stdout);
            }
            Err(e) => {
                eprintln!("nox: cannot write the JSON reply: {e}");
                return ExitCode::from(ErrorKind::Failed.exit_code());
            }
        }
    } else {
        if let Some(d) = &reply.data {
            text(d);
        }
        if let Some(e) = &reply.error {
            eprintln!("nox {command}: {}", e.message);
        }
    }
    ExitCode::from(code)
}

/// `finish` for a command whose data has no text form (the text is the
/// progress it printed, e.g. `attached 1-2 to chat`)
pub fn finish_quiet<T: Serialize>(command: &str, o: Outcome<T>) -> ExitCode {
    finish(command, o, |_| {})
}

/// Yes/no question: on a terminal `<question> [y/N] ` on stderr (stdin
/// answers), else (menu, keybind) a rofi dialog with No (default) and Yes.
/// Anything but a clear yes, or no rofi, is no.
pub fn confirm(question: &str) -> bool {
    use std::io::{BufRead, IsTerminal};
    if std::io::stdin().is_terminal() {
        eprint!("{question} [y/N] ");
        let _ = std::io::stderr().flush();
        let mut line = String::new();
        let _ = std::io::stdin().lock().read_line(&mut line);
        return is_yes(&line);
    }
    let child = std::process::Command::new("rofi")
        .args([
            "-dmenu",
            "-i",
            "-no-custom",
            "-p",
            question,
            "-theme",
            "/etc/xdg/rofi/config.rasi",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn();
    let Ok(mut child) = child else {
        return false;
    };
    if let Some(mut pipe) = child.stdin.take() {
        let _ = crate::sys::write_child(&mut pipe, b"No\nYes\n");
    }
    child
        .wait_with_output()
        .is_ok_and(|o| String::from_utf8_lossy(&o.stdout).trim() == "Yes")
}

/// The one yes rule of every question: y or yes (any case)
pub fn is_yes(answer: &str) -> bool {
    matches!(answer.trim().to_ascii_lowercase().as_str(), "y" | "yes")
}

/// The confirmation of a command that needs one unless `-y`. None: go on.
/// Some(exit): the command ends here, `--json` without `--yes` (usage, no
/// dialog) or not confirmed (cancelled, 130, "aborted")
pub fn gate(command: &str, yes: bool, question: &str) -> Option<ExitCode> {
    if yes {
        return None;
    }
    let o = if json() {
        Outcome::<()>::fail(
            ErrorKind::Usage,
            "--json needs --yes (the question needs a person)",
        )
    } else if confirm(question) {
        return None;
    } else {
        Outcome::<()>::fail(ErrorKind::Cancelled, "aborted")
    };
    Some(finish_quiet(command, o))
}

/// Text from a VM for the terminal: control characters (escape sequences,
/// carriage returns, …) as `?`; newline and tab stay
pub fn untrusted(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c.is_control() && c != '\n' && c != '\t' {
                '?'
            } else {
                c
            }
        })
        .collect()
}

/// One line of text from a VM: `untrusted`, and newline and tab as `?` too
pub fn untrusted_line(s: &str) -> String {
    s.chars()
        .map(|c| if c.is_control() { '?' } else { c })
        .collect()
}

/// A line for people: stdout, under --json stderr
pub fn say(line: &str) {
    if json() {
        eprintln!("{line}");
    } else {
        println!("{line}");
    }
}

/// stdout of a child process nox runs: inherited, under --json stderr
pub fn child_stdout() -> Stdio {
    if json() {
        Stdio::from(
            std::io::stderr()
                .as_fd()
                .try_clone_to_owned()
                .expect("dup stderr"),
        )
    } else {
        Stdio::inherit()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn yes_answers() {
        for y in ["y", "Y", "yes", "YES\n", " y "] {
            assert!(is_yes(y), "{y:?}");
        }
        for n in ["", "n", "no", "yep", "j", "ja", "yes please"] {
            assert!(!is_yes(n), "{n:?}");
        }
        assert!(gate("t", true, "q").is_none());
    }

    #[test]
    fn untrusted_text() {
        let evil = "x\u{1b}]0;pwn\u{7}\nexit\t0\r\u{9b}2J";
        assert_eq!(untrusted(evil), "x?]0;pwn?\nexit\t0??2J");
        assert_eq!(untrusted_line(evil), "x?]0;pwn??exit?0??2J");
        assert_eq!(untrusted("ok: 3 new\n"), "ok: 3 new\n");
    }

    #[test]
    fn outcomes() {
        let o: Outcome<u32> = Err(err(ErrorKind::NotFound, "no VM x")).into();
        assert_eq!(o.data, None);
        assert_eq!(o.error.unwrap().kind, ErrorKind::NotFound);
        let p = Outcome::partial(3u32, ErrorKind::Failed, "1 of 3 failed");
        assert_eq!(p.data, Some(3));
        assert_eq!(finish_quiet("t", Outcome::ok(1u32)), ExitCode::SUCCESS);
        assert_eq!(
            finish_quiet::<u32>("t", Outcome::fail(ErrorKind::Conflict, "x")),
            ExitCode::from(5)
        );
    }
}
