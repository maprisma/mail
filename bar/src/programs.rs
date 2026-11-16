//! The program the bar icon starts: the window (`maprisma-mail`, single instance: a second
//! start toggles it with `--toggle` or hands it words such as `--compose`). Looked for next to
//! the bar program (an install puts them together), then in ~/.local/bin, then on PATH. Argv
//! only, never a shell.
use std::path::{Path, PathBuf};

pub const WINDOW: &str = "maprisma-mail";

/// [name] next to [exe], else ~/.local/bin/[name], else the bare name (PATH).
pub fn program(name: &str, exe: Option<&Path>, home: &Path) -> PathBuf {
    if let Some(sibling) = exe.and_then(Path::parent).map(|dir| dir.join(name))
        && sibling.is_file()
    {
        return sibling;
    }
    let local = home.join(".local/bin").join(name);
    if local.is_file() { local } else { PathBuf::from(name) }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Command {
    pub program: PathBuf,
    pub args: Vec<String>,
}

impl Command {
    /// Starts it in the background (stdin closed); a thread reaps it.
    pub fn spawn(&self) -> std::io::Result<()> {
        let mut child = std::process::Command::new(&self.program).args(&self.args).stdin(std::process::Stdio::null()).spawn()?;
        std::thread::spawn(move || {
            let _ = child.wait();
        });
        Ok(())
    }

    /// [spawn], a failure written to stderr (the bar has nowhere else to say it).
    pub fn spawn_logged(&self) {
        if let Err(e) = self.spawn() {
            eprintln!("maprisma-mail bar: {}: {e}", self.program.display());
        }
    }
}

/// The window program, found once.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Programs {
    pub window: PathBuf,
}

impl Programs {
    pub fn find(exe: Option<&Path>, home: &Path) -> Self {
        Programs { window: program(WINDOW, exe, home) }
    }

    pub fn session() -> Self {
        Self::find(std::env::current_exe().ok().as_deref(), &crate::paths::Paths::session().home)
    }

    fn window_with(&self, args: &[&str]) -> Command {
        Command { program: self.window.clone(), args: args.iter().map(|a| a.to_string()).collect() }
    }

    /// Left click: the window's own toggle (shown, in front or not → hidden; else shown and raised).
    pub fn toggle(&self) -> Command {
        self.window_with(&["--toggle"])
    }

    /// Open (menu): shows and raises the window.
    pub fn open(&self) -> Command {
        self.window_with(&[])
    }

    /// Middle click and Compose (menu): the window with a new message.
    pub fn compose(&self) -> Command {
        self.window_with(&["--compose"])
    }

    /// Check for mail (menu): a running window checks every account and stays as it is; a
    /// closed one starts (and checks as it starts).
    pub fn check(&self) -> Command {
        self.window_with(&["--check"])
    }

    pub fn settings(&self) -> Command {
        self.window_with(&["--page", "settings"])
    }

    /// At login: Mail starts without its window and checks in the background.
    pub fn background(&self) -> Command {
        self.window_with(&["--hidden"])
    }

    /// Quit Maprisma Mail (menu): the running app ends (not while mail waits to be sent).
    pub fn quit(&self) -> Command {
        self.window_with(&["--quit"])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finding_the_program() {
        let root = std::env::temp_dir().join(format!("mail-bar-programs-{}", std::process::id()));
        let bin = root.join("prefix/bin");
        let home = root.join("home");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::create_dir_all(home.join(".local/bin")).unwrap();
        let tray = bin.join("maprisma-mail-tray");
        assert_eq!(program(WINDOW, Some(&tray), &home), PathBuf::from(WINDOW));
        std::fs::write(home.join(".local/bin").join(WINDOW), "").unwrap();
        assert_eq!(program(WINDOW, Some(&tray), &home), home.join(".local/bin").join(WINDOW));
        std::fs::write(bin.join(WINDOW), "").unwrap();
        assert_eq!(program(WINDOW, Some(&tray), &home), bin.join(WINDOW));
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn commands() {
        let p = Programs { window: "w".into() };
        let args = |c: Command| (c.program.to_string_lossy().into_owned(), c.args.join(" "));
        assert_eq!(args(p.toggle()), ("w".into(), "--toggle".into()));
        assert_eq!(args(p.open()), ("w".into(), String::new()));
        assert_eq!(args(p.compose()), ("w".into(), "--compose".into()));
        assert_eq!(args(p.check()), ("w".into(), "--check".into()));
        assert_eq!(args(p.settings()), ("w".into(), "--page settings".into()));
        assert_eq!(args(p.background()), ("w".into(), "--hidden".into()));
        assert_eq!(args(p.quit()), ("w".into(), "--quit".into()));
    }
}
