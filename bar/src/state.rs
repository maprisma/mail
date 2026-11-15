//! What the bar icon shows, from the file the window writes when its unread count or its
//! accounts' state changes (packages/maprisma_mail_core/lib/src/bar_state.dart):
//!
//! ```text
//! {"version": 1, "pid": 4242, "unread": 3, "accounts": 2, "accounts_ok": true}
//! ```
//!
//! The file is small and in memory (XDG_RUNTIME_DIR), so it is simply read every few seconds.
//! A missing or broken file, or one whose window process is gone (a crash leaves the file), means
//! the window is closed: the plain icon.
use crate::i18n::{tr, trf};
use crate::paths::Paths;
use std::path::Path;

/// The window's state as the bar sees it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Status {
    /// The window's process runs (shown or hidden).
    pub running: bool,
    pub unread: u64,
    pub accounts: u64,
    /// Every account's last check worked.
    pub accounts_ok: bool,
}

/// The file's values and the window's pid, or None when it isn't a state file of version 1.
pub fn parse_state(text: &str) -> Option<(u32, Status)> {
    let v: serde_json::Value = serde_json::from_str(text).ok()?;
    if v.get("version")?.as_u64()? != 1 {
        return None;
    }
    let pid = u32::try_from(v.get("pid")?.as_u64()?).ok().filter(|p| *p > 0)?;
    let count = |k: &str| v.get(k).and_then(|x| x.as_u64()).unwrap_or(0);
    Some((pid, Status { running: true, unread: count("unread"), accounts: count("accounts"), accounts_ok: v.get("accounts_ok").and_then(|x| x.as_bool()).unwrap_or(true) }))
}

/// The process [pid] is a Maprisma Mail window (its `comm` under [proc], normally /proc). A pid
/// taken over by another program after a crash does not count.
pub fn window_alive(proc: &Path, pid: u32) -> bool {
    std::fs::read_to_string(proc.join(pid.to_string()).join("comm")).map(|c| c.trim_end() == crate::programs::WINDOW).unwrap_or(false)
}

/// The state now: from the file when its window runs, else closed.
pub fn read(paths: &Paths, proc: &Path) -> Status {
    let Some(file) = paths.state() else { return Status::default() };
    // a few hundred bytes; anything much larger is not ours
    let Ok(meta) = std::fs::symlink_metadata(&file) else { return Status::default() };
    if !meta.is_file() || meta.len() > 4096 {
        return Status::default();
    }
    match std::fs::read_to_string(&file).ok().as_deref().and_then(parse_state) {
        Some((pid, status)) if window_alive(proc, pid) => status,
        _ => Status::default(),
    }
}

/// The icon's state, most important first.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Look {
    /// An account could not be checked (signed out, refused, no connection).
    Problem,
    /// Unread mail.
    Unread,
    /// The window runs; nothing unread.
    Idle,
    /// The window is closed (or never wrote its state).
    Closed,
}

pub fn look(s: &Status) -> Look {
    if !s.running {
        Look::Closed
    } else if !s.accounts_ok {
        Look::Problem
    } else if s.unread > 0 {
        Look::Unread
    } else {
        Look::Idle
    }
}

/// Symbolic icons (currentColor + KDE's ColorScheme-Text); closed and idle share the plain one.
pub fn icon(look: Look) -> &'static str {
    match look {
        Look::Problem => "io.github.ubruckhaus.CosmicMaprismaMail-problem-symbolic",
        Look::Unread => "io.github.ubruckhaus.CosmicMaprismaMail-unread-symbolic",
        Look::Idle | Look::Closed => "io.github.ubruckhaus.CosmicMaprismaMail-symbolic",
    }
}

pub const ALL_ICONS: [Look; 3] = [Look::Idle, Look::Unread, Look::Problem];

/// Every text of the bar, for the translation test (tools/i18n-keys reads the tr() calls).
pub const TEXTS: &[&str] = &[
    "Maprisma Mail",
    "Maprisma Mail is closed: click to open it",
    "No unread mail",
    "1 unread message",
    "{0} unread messages",
    "An account could not be checked: open Maprisma Mail",
    "No account yet",
    "Open Maprisma Mail",
    "Compose",
    "Check for mail",
    "Settings…",
    "Quit tray",
];

/// The tooltip's lines.
pub fn status_lines(s: &Status) -> Vec<String> {
    if !s.running {
        return vec![tr("Maprisma Mail is closed: click to open it")];
    }
    let mut lines = vec![];
    if s.accounts == 0 {
        lines.push(tr("No account yet"));
        return lines;
    }
    match s.unread {
        0 => lines.push(tr("No unread mail")),
        1 => lines.push(tr("1 unread message")),
        n => lines.push(trf("{0} unread messages", &[&n.to_string()])),
    }
    if !s.accounts_ok {
        lines.push(tr("An account could not be checked: open Maprisma Mail"));
    }
    lines
}

/// The count next to the applet's icon ('' when nothing is unread; "99+" above 99).
pub fn badge(s: &Status) -> String {
    match s.unread {
        _ if !s.running => String::new(),
        0 => String::new(),
        n if n > 99 => "99+".into(),
        n => n.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("mail-bar-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn parsing() {
        let (pid, s) = parse_state(r#"{"version":1,"pid":42,"unread":3,"accounts":2,"accounts_ok":false}"#).unwrap();
        assert_eq!(pid, 42);
        assert_eq!(s, Status { running: true, unread: 3, accounts: 2, accounts_ok: false });
        assert!(parse_state(r#"{"version":2,"pid":42}"#).is_none(), "another version");
        assert!(parse_state(r#"{"version":1,"pid":0}"#).is_none());
        assert!(parse_state(r#"{"version":1}"#).is_none());
        assert!(parse_state("{broken").is_none());
        let (_, minimal) = parse_state(r#"{"version":1,"pid":7}"#).unwrap();
        assert!(minimal.accounts_ok && minimal.unread == 0);
    }

    #[test]
    fn looks() {
        let on = Status { running: true, accounts: 1, accounts_ok: true, unread: 0 };
        assert_eq!(look(&Status::default()), Look::Closed);
        assert_eq!(look(&on), Look::Idle);
        assert_eq!(look(&Status { unread: 2, ..on.clone() }), Look::Unread);
        assert_eq!(look(&Status { unread: 2, accounts_ok: false, ..on.clone() }), Look::Problem, "a problem beats unread");
        assert_eq!(look(&Status { unread: 5, running: false, ..on }), Look::Closed, "a closed window's count is not shown");
        assert_eq!(icon(Look::Closed), icon(Look::Idle));
        for l in ALL_ICONS {
            assert!(icon(l).starts_with(crate::APP_ID) && icon(l).ends_with("-symbolic"));
        }
    }

    #[test]
    fn lines_and_badge() {
        crate::i18n::set_language("en");
        let on = Status { running: true, accounts: 1, accounts_ok: true, unread: 0 };
        assert_eq!(status_lines(&Status::default()), ["Maprisma Mail is closed: click to open it"]);
        assert_eq!(status_lines(&on), ["No unread mail"]);
        assert_eq!(status_lines(&Status { unread: 1, ..on.clone() }), ["1 unread message"]);
        assert_eq!(status_lines(&Status { unread: 4, accounts_ok: false, ..on.clone() }), ["4 unread messages", "An account could not be checked: open Maprisma Mail"]);
        assert_eq!(status_lines(&Status { accounts: 0, ..on.clone() }), ["No account yet"]);
        assert_eq!(badge(&on), "");
        assert_eq!(badge(&Status { unread: 7, ..on.clone() }), "7");
        assert_eq!(badge(&Status { unread: 120, ..on.clone() }), "99+");
        assert_eq!(badge(&Status { unread: 7, running: false, ..on }), "");
    }

    #[test]
    fn reading_the_file() {
        let root = temp("read");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        assert_eq!(read(&paths, &proc), Status::default(), "no file: closed");
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::write(paths.state().unwrap(), r#"{"version":1,"pid":4242,"unread":3,"accounts":1,"accounts_ok":true}"#).unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "its window is gone (a crash left the file)");
        std::fs::create_dir_all(proc.join("4242")).unwrap();
        std::fs::write(proc.join("4242/comm"), "bash\n").unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "the pid belongs to another program now");
        std::fs::write(proc.join("4242/comm"), "maprisma-mail\n").unwrap();
        assert_eq!(read(&paths, &proc), Status { running: true, unread: 3, accounts: 1, accounts_ok: true });
        std::fs::write(paths.state().unwrap(), "x".repeat(5000)).unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "too large");
        std::fs::remove_file(paths.state().unwrap()).unwrap();
        #[cfg(unix)]
        {
            let other = root.join("other.json");
            std::fs::write(&other, r#"{"version":1,"pid":4242,"unread":9}"#).unwrap();
            std::os::unix::fs::symlink(&other, paths.state().unwrap()).unwrap();
            assert_eq!(read(&paths, &proc), Status::default(), "a link is not followed");
        }
        assert_eq!(read(&Paths { runtime: None, ..paths }, &proc), Status::default());
        std::fs::remove_dir_all(&root).unwrap();
    }
}
