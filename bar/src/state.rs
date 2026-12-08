//! What the bar icon shows, from the file the window writes when its unread count or its
//! accounts' state changes (packages/maprisma_mail_core/lib/src/bar_state.dart):
//!
//! ```text
//! {"version": 1, "pid": 4242, "start": 123456, "unread": 3, "accounts": 2, "accounts_ok": true}
//! ```
//!
//! The file is small and in memory (XDG_RUNTIME_DIR), so it is simply read every few seconds.
//! The file is trusted only while the process it names runs: the same pid, the same start time
//! (field 22 of /proc/<pid>/stat, so a reused pid does not count) and the name maprisma-mail.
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

/// The window's process as the file names it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Process {
    pub pid: u32,
    /// Start time in clock ticks since boot (field 22 of /proc/<pid>/stat).
    pub start: u64,
}

/// The file's values and the window's process, or None when it isn't a state file of version 1
/// with a pid and a start time.
pub fn parse_state(text: &str) -> Option<(Process, Status)> {
    let v: serde_json::Value = serde_json::from_str(text).ok()?;
    if v.get("version")?.as_u64()? != 1 {
        return None;
    }
    let pid = u32::try_from(v.get("pid")?.as_u64()?).ok().filter(|p| *p > 0)?;
    let start = v.get("start")?.as_u64().filter(|s| *s > 0)?;
    let count = |k: &str| v.get(k).and_then(|x| x.as_u64()).unwrap_or(0);
    Some((Process { pid, start }, Status { running: true, unread: count("unread"), accounts: count("accounts"), accounts_ok: v.get("accounts_ok").and_then(|x| x.as_bool()).unwrap_or(true) }))
}

/// Field 22 (`starttime`) of a stat line; the name in field 2 may hold spaces or ')', so the
/// fields are counted after the last ')'.
pub fn start_time(stat: &str) -> Option<u64> {
    let rest = &stat[stat.rfind(')')? + 1..];
    rest.split_whitespace().nth(19)?.parse().ok()
}

/// The process is the Maprisma Mail window the file names (under [proc], normally /proc): same
/// start time and name. A pid reused after a crash, by Mail or another program, does not count.
pub fn window_alive(proc: &Path, p: Process) -> bool {
    let dir = proc.join(p.pid.to_string());
    let named = std::fs::read_to_string(dir.join("comm")).map(|c| c.trim_end() == crate::programs::WINDOW).unwrap_or(false);
    named && std::fs::read_to_string(dir.join("stat")).ok().as_deref().and_then(start_time) == Some(p.start)
}

/// The state now: from the file when its window runs, else closed.
pub fn read(paths: &Paths, proc: &Path) -> Status {
    Reader::default().read(paths, proc)
}

/// The file's values, or None when it is missing, too large, a link or broken.
fn read_file(file: &Path) -> Option<(Process, Status)> {
    // a few hundred bytes; anything much larger is not ours
    let meta = std::fs::symlink_metadata(file).ok()?;
    if !meta.is_file() || meta.len() > 4096 {
        return None;
    }
    std::fs::read_to_string(file).ok().as_deref().and_then(parse_state)
}

/// [read] for a bar that looks every few seconds: the file is read again only when it changed;
/// whether its window still runs is checked every time.
#[derive(Clone, Debug, Default)]
pub struct Reader {
    watch: crate::stamp::Watch,
    parsed: Option<(Process, Status)>,
}

impl Reader {
    pub fn read(&mut self, paths: &Paths, proc: &Path) -> Status {
        let Some(file) = paths.state() else { return Status::default() };
        if self.watch.changed(&file) {
            self.parsed = read_file(&file);
        }
        match &self.parsed {
            Some((process, status)) if window_alive(proc, *process) => status.clone(),
            _ => Status::default(),
        }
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
        Look::Unread => "io.github.ubruckhaus.CosmicMaprismaMail-unread-active-symbolic",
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
    "Quit Maprisma Mail",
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
        let (process, s) = parse_state(r#"{"version":1,"pid":42,"start":777,"unread":3,"accounts":2,"accounts_ok":false}"#).unwrap();
        assert_eq!(process, Process { pid: 42, start: 777 });
        assert!(parse_state(r#"{"version":1,"pid":42,"unread":3}"#).is_none(), "no start time: not trusted");
        assert!(parse_state(r#"{"version":1,"pid":42,"start":0}"#).is_none());
        assert_eq!(s, Status { running: true, unread: 3, accounts: 2, accounts_ok: false });
        assert!(parse_state(r#"{"version":2,"pid":42}"#).is_none(), "another version");
        assert!(parse_state(r#"{"version":1,"pid":0}"#).is_none());
        assert!(parse_state(r#"{"version":1}"#).is_none());
        assert!(parse_state("{broken").is_none());
        let (_, minimal) = parse_state(r#"{"version":1,"pid":7,"start":1}"#).unwrap();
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
    fn start_times() {
        assert_eq!(start_time("42 (a) b)) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 123456 9"), Some(123456), "a name with ') ' in it");
        assert_eq!(start_time("42 (maprisma-mail) S 1"), None);
        assert_eq!(start_time("garbage"), None);
        let own = std::fs::read_to_string("/proc/self/stat").unwrap();
        assert!(start_time(&own).unwrap() > 0);
    }

    #[test]
    fn reading_the_file() {
        let root = temp("read");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        assert_eq!(read(&paths, &proc), Status::default(), "no file: closed");
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::write(paths.state().unwrap(), r#"{"version":1,"pid":4242,"start":5000,"unread":3,"accounts":1,"accounts_ok":true}"#).unwrap();
        let stat = |start: u64| format!("4242 (maprisma-mail) S 1 4242 4242 0 -1 4194560 100 0 0 0 5 3 0 0 20 0 30 0 {start} 1000 50");
        assert_eq!(read(&paths, &proc), Status::default(), "its window is gone (a crash left the file)");
        std::fs::create_dir_all(proc.join("4242")).unwrap();
        std::fs::write(proc.join("4242/stat"), stat(5000)).unwrap();
        std::fs::write(proc.join("4242/comm"), "bash\n").unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "the pid belongs to another program now");
        std::fs::write(proc.join("4242/comm"), "maprisma-mail\n").unwrap();
        assert_eq!(read(&paths, &proc), Status { running: true, unread: 3, accounts: 1, accounts_ok: true });
        std::fs::write(proc.join("4242/stat"), stat(9999)).unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "the pid was reused by a later maprisma-mail (or a program naming itself so)");
        std::fs::remove_file(proc.join("4242/stat")).unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "no stat: not trusted");
        std::fs::write(proc.join("4242/stat"), stat(5000)).unwrap();
        std::fs::write(paths.state().unwrap(), "x".repeat(5000)).unwrap();
        assert_eq!(read(&paths, &proc), Status::default(), "too large");
        std::fs::remove_file(paths.state().unwrap()).unwrap();
        #[cfg(unix)]
        {
            let other = root.join("other.json");
            std::fs::write(&other, r#"{"version":1,"pid":4242,"start":5000,"unread":9}"#).unwrap();
            std::os::unix::fs::symlink(&other, paths.state().unwrap()).unwrap();
            assert_eq!(read(&paths, &proc), Status::default(), "a link is not followed");
        }
        assert_eq!(read(&Paths { runtime: None, ..paths }, &proc), Status::default());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn reader_reads_only_changes() {
        let root = temp("reader");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        let mut r = Reader::default();
        assert_eq!(r.read(&paths, &proc), Status::default(), "no file: closed");
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::create_dir_all(proc.join("4242")).unwrap();
        let stat = "4242 (maprisma-mail) S 1 4242 4242 0 -1 4194560 100 0 0 0 5 3 0 0 20 0 30 0 5000 1000 50";
        std::fs::write(proc.join("4242/stat"), stat).unwrap();
        std::fs::write(proc.join("4242/comm"), "maprisma-mail\n").unwrap();
        std::fs::write(paths.state().unwrap(), r#"{"version":1,"pid":4242,"start":5000,"unread":3,"accounts":1}"#).unwrap();
        assert_eq!(r.read(&paths, &proc).unread, 3, "a new file is read");
        std::fs::write(paths.state().unwrap(), r#"{"version":1,"pid":4242,"start":5000,"unread":7,"accounts":1}"#).unwrap();
        assert_eq!(r.read(&paths, &proc).unread, 7, "a changed file is read again");
        std::fs::remove_dir_all(proc.join("4242")).unwrap();
        assert_eq!(r.read(&paths, &proc), Status::default(), "same file, its window gone: closed");
        std::fs::remove_file(paths.state().unwrap()).unwrap();
        assert_eq!(r.read(&paths, &proc), Status::default());
        std::fs::remove_dir_all(&root).unwrap();
    }
}
