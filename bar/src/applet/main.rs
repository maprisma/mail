//! maprisma-mail-applet: Maprisma Mail's icon in the COSMIC panel (KDE and Hyprland have the
//! tray). Minimal on purpose: the icon shows the window's state (plain, unread with the count,
//! an account's problem) and a click toggles the window (`maprisma-mail --toggle`). The applet
//! itself (panel size, click on press, the badge, the watch loop) is maprisma-kit-applet's.
use mail_bar::APP_ID;
use mail_bar::paths::Paths;
use mail_bar::programs::{Command, Programs, WHO};
use mail_bar::state::{self, Status};
use maprisma_kit_applet::bar::{self, Bar, Face, TooltipAt, Watch};
use maprisma_kit_applet::watch::Language;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::time::Duration;

fn main() -> maprisma_kit_applet::cosmic::iced::Result {
    bar::run::<Mail>()
}

/// At login: Mail starts hidden and checks in the background, so the icon shows new mail
/// (`--hidden`, when it isn't running, keeps checking and has an account).
fn background_start(paths: &Paths, programs: &Programs, proc: &Path) -> Option<Command> {
    paths.start_in_background(&state::read(paths, proc)).then(|| programs.background())
}

struct Mail;

impl Bar for Mail {
    const APP_ID: &'static str = APP_ID;
    const AUTOSIZE_ID: &'static str = "mail-autosize";
    /// Below the icon, as it always was.
    const TOOLTIP_AT: TooltipAt = TooltipAt::Bottom;
    type State = Status;
    type Watch = MailWatch;

    fn init() -> Status {
        if let Some(c) = background_start(&Paths::session(), &Programs::session(), Path::new("/proc")) {
            c.spawn_logged(WHO);
        }
        // the first state comes from the loop, as before
        Status::default()
    }

    fn face(status: &Status) -> Face {
        Face::symbolic(state::icon(state::look(status))).badge(Some(state::badge(status)))
    }

    fn tooltip(status: &Status) -> Option<String> {
        Some(state::status_lines(status).join("\n"))
    }

    fn click(_: &Status) {
        Programs::session().toggle().spawn_logged(WHO);
    }
}

/// The window's state every 2 s (a tiny file in memory, read when it changed, and its process in
/// /proc); the language when the settings file changed.
struct MailWatch {
    paths: Paths,
    /// /proc (another folder in tests).
    proc: PathBuf,
    language: Language,
    reader: state::Reader,
}

impl MailWatch {
    fn new(paths: Paths, proc: &Path) -> Self {
        MailWatch { language: Language::new(paths.settings()), paths, proc: proc.to_path_buf(), reader: state::Reader::default() }
    }
}

impl Watch for MailWatch {
    type State = Status;
    const PERIOD: Duration = Duration::from_secs(2);

    fn start() -> Option<Self> {
        Some(Self::new(Paths::session(), Path::new("/proc")))
    }

    fn language_changed(&mut self) -> bool {
        let paths = &self.paths;
        self.language.check(|_| mail_bar::i18n::set_language(&paths.language()))
    }

    fn read(&mut self) -> impl Future<Output = Status> + Send {
        std::future::ready(self.reader.read(&self.paths, &self.proc))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// The bar's language is one per process: tests that set it take turns.
    static LANGUAGE: Mutex<()> = Mutex::new(());

    fn status(unread: u64, accounts_ok: bool) -> Status {
        Status { running: true, unread, accounts: 1, accounts_ok }
    }

    #[test]
    fn ids_and_loop_as_before() {
        assert_eq!(<Mail as Bar>::APP_ID, "io.github.ubruckhaus.CosmicMaprismaMail");
        assert_eq!(Mail::AUTOSIZE_ID, "mail-autosize");
        assert_eq!(Mail::TOOLTIP_AT, TooltipAt::Bottom);
        const { assert!(!Mail::KEEP_FONTS) };
        assert_eq!(MailWatch::PERIOD, Duration::from_secs(2));
    }

    #[test]
    fn faces() {
        let closed = Mail::face(&Status::default());
        assert_eq!(closed, Face::symbolic(state::icon(state::Look::Closed)), "plain, no badge, no accent");
        let unread = Mail::face(&status(3, true));
        assert_eq!(unread.icon, state::icon(state::Look::Unread));
        assert_eq!(unread.badge.as_deref(), Some(state::badge(&status(3, true)).as_str()));
        assert!(unread.badge.is_some() && unread.symbolic && !unread.accent);
        let problem = Mail::face(&status(0, false));
        assert_eq!(problem.icon, state::icon(state::Look::Problem));
        assert_eq!(problem.badge, Some(state::badge(&status(0, false))).filter(|b| !b.is_empty()));
        let idle = Mail::face(&status(0, true));
        assert_eq!(idle, Face::symbolic(state::icon(state::Look::Idle)), "running, nothing unread: no badge");
    }

    #[test]
    fn tooltips() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        mail_bar::i18n::set_language("en");
        for s in [Status::default(), status(3, true), status(1, true), status(0, false)] {
            assert_eq!(Mail::tooltip(&s), Some(state::status_lines(&s).join("\n")));
        }
        assert!(Mail::tooltip(&status(3, true)).unwrap().contains('3'));
    }

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("mail-applet-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("config")).unwrap();
        dir
    }

    fn paths_in(root: &Path) -> Paths {
        Paths { home: root.to_path_buf(), config: root.join("config"), runtime: Some(root.join("run")) }
    }

    #[test]
    fn the_watch_follows_the_language() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        let root = temp("lang");
        let mut watch = MailWatch::new(paths_in(&root), &root.join("proc"));
        std::fs::write(watch.paths.settings(), r#"{"language": "fr"}"#).unwrap();
        assert!(watch.language_changed(), "the first look");
        assert_eq!(mail_bar::i18n::current(), "fr");
        assert!(!watch.language_changed(), "unchanged");
        std::fs::write(watch.paths.settings(), r#"{"language": "pl", "keep_running": true}"#).unwrap();
        assert!(watch.language_changed());
        assert_eq!(mail_bar::i18n::current(), "pl");
        mail_bar::i18n::set_language("en");
        std::fs::remove_dir_all(&root).unwrap();
    }

    fn write_window(root: &Path, state: &str) {
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::write(root.join("run/state.json"), state).unwrap();
        let proc = root.join("proc/4242");
        std::fs::create_dir_all(&proc).unwrap();
        std::fs::write(proc.join("comm"), "maprisma-mail\n").unwrap();
        std::fs::write(proc.join("stat"), "4242 (maprisma-mail) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 5000 1").unwrap();
    }

    #[test]
    fn the_watch_reads_the_state_file() {
        let root = temp("read");
        let mut watch = MailWatch::new(paths_in(&root), &root.join("proc"));
        let rt = tokio::runtime::Builder::new_current_thread().build().unwrap();
        assert_eq!(rt.block_on(watch.read()), Status::default(), "no file: closed");
        write_window(&root, r#"{"version": 1, "pid": 4242, "start": 5000, "unread": 3, "accounts": 2, "accounts_ok": true}"#);
        assert_eq!(rt.block_on(watch.read()), Status { running: true, unread: 3, accounts: 2, accounts_ok: true });
        std::fs::remove_dir_all(root.join("proc")).unwrap();
        assert_eq!(rt.block_on(watch.read()), Status::default(), "its window is gone");
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn starts_in_the_background_only_when_it_should() {
        let root = temp("background");
        let paths = paths_in(&root);
        let proc = root.join("proc");
        let programs = Programs { window: "w".into() };
        assert_eq!(background_start(&paths, &programs, &proc), None, "no account yet");
        std::fs::create_dir_all(root.join("config/omamail")).unwrap();
        std::fs::write(root.join("config/omamail/accounts.json"), r#"{"version":1,"accounts":[{"email":"a@b.c"}]}"#).unwrap();
        assert_eq!(background_start(&paths, &programs, &proc), Some(Command::new("w", &["--hidden"])));
        write_window(&root, r#"{"version": 1, "pid": 4242, "start": 5000}"#);
        assert_eq!(background_start(&paths, &programs, &proc), None, "already running");
        std::fs::remove_dir_all(root.join("proc")).unwrap();
        std::fs::write(paths.settings(), r#"{"keep_running": false}"#).unwrap();
        assert_eq!(background_start(&paths, &programs, &proc), None, "switched off");
        std::fs::remove_dir_all(&root).unwrap();
    }
}
