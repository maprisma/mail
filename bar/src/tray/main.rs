//! maprisma-mail-tray: Maprisma Mail's icon in the KDE Plasma tray and Maprisma Shell's on
//! Hyprland (COSMIC has the applet). Left click toggles the window (`maprisma-mail --toggle`),
//! middle click writes a new message (`--compose`); the menu: Open Maprisma Mail, Compose, Check
//! for mail (`--check`: a running window checks every account and stays as it is), Settings…
//! (`--page settings`), Quit Maprisma Mail (`--quit`, while it runs), Quit tray. At login the tray
//! starts Mail hidden (`--hidden`) when Settings › Keep checking … is on. The icon follows the state the window writes (src/state.rs):
//! plain while closed or nothing is unread, the unread variant with the count in the tooltip,
//! the problem one when an account could not be checked.
use mail_bar::i18n::tr;
use mail_bar::paths::Paths;
use mail_bar::programs::Programs;
use mail_bar::state::{self, Look, Status};
use mail_bar::{SNI_ID, TRAY_NAME};
use maprisma_kit_tray::{Event, MenuItem, Tray};
use std::{error::Error, path::Path, time::Duration};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    /// Left click: the window shows or hides.
    Toggle,
    Open,
    /// Middle click and the menu: a new message.
    Compose,
    Check,
    Settings,
    /// Quit Maprisma Mail (shown while it runs).
    QuitMail,
    Quit,
}

/// The app's menu entry, with what it does.
#[derive(Clone, Debug, PartialEq)]
struct Item {
    id: i32,
    label: String,
    separator: bool,
    children: Vec<Item>,
    action: Option<Action>,
}

impl Item {
    fn find(&self, id: i32) -> Option<&Self> {
        if self.id == id { Some(self) } else { self.children.iter().find_map(|c| c.find(id)) }
    }

    /// What clicking the entry [id] does.
    fn activate(&self, id: i32) -> Option<Action> {
        self.find(id).and_then(|i| i.action)
    }
}

fn menu(status: &Status) -> Item {
    let item = |id, label: String, action| Item { id, label, separator: false, children: vec![], action };
    let mut separator = item(5, String::new(), None);
    separator.separator = true;
    let mut root = item(0, String::new(), None);
    root.children = vec![
        item(1, tr("Open Maprisma Mail"), Some(Action::Open)),
        item(2, tr("Compose"), Some(Action::Compose)),
        item(3, tr("Check for mail"), Some(Action::Check)),
        item(4, tr("Settings…"), Some(Action::Settings)),
        separator,
    ];
    if status.running {
        root.children.push(item(7, tr("Quit Maprisma Mail"), Some(Action::QuitMail)));
    }
    root.children.push(item(6, tr("Quit tray"), Some(Action::Quit)));
    root
}

/// The app's menu as the shared tray shows it.
fn menu_of(item: &Item) -> MenuItem {
    let entry = if item.separator { MenuItem::separator(item.id) } else { MenuItem::item(item.id, item.label.clone()) };
    entry.children(item.children.iter().map(menu_of).collect())
}

/// The SNI status of a look: NeedsAttention while an account has a problem (Plasma shows the
/// icon even when it hides others), the rest is active.
fn sni_status(look: Look) -> maprisma_kit_tray::Status {
    if look == Look::Problem { maprisma_kit_tray::Status::NeedsAttention } else { maprisma_kit_tray::Status::Active }
}

/// Everything the tray shows for [status], in the current language. The title starts with
/// "Maprisma" in every language: the KDE "Maprisma Icons" widget picks it up.
fn look(status: &Status) -> maprisma_kit_tray::Look {
    let now = state::look(status);
    maprisma_kit_tray::Look {
        id: SNI_ID.into(),
        title: tr("Maprisma Mail"),
        status: sni_status(now),
        icon_name: state::icon(now).into(),
        attention_icon_name: state::icon(Look::Problem).into(),
        tooltip_title: tr("Maprisma Mail"),
        tooltip_body: state::status_lines(status).join("\n"),
        menu: menu_of(&menu(status)),
        ..Default::default()
    }
}

/// Shows [status] (or the same again in a new language): icon, status, title, tooltip, menu.
async fn refresh(tray: &Tray, status: &Status) -> Result<(), Box<dyn Error>> {
    let next = look(status);
    tray.update(|l| {
        l.status = next.status;
        l.icon_name = next.icon_name;
        l.title = next.title;
        l.tooltip_title = next.tooltip_title;
        l.tooltip_body = next.tooltip_body;
        l.menu = next.menu;
    })
    .await?;
    Ok(())
}

/// What a tray event does: left click toggles, middle click writes a new message; [status]
/// is what the menu showed (Quit Maprisma Mail only while it runs).
fn action_of(event: Event, status: &Status) -> Option<Action> {
    match event {
        Event::Activate { .. } => Some(Action::Toggle),
        Event::SecondaryActivate { .. } => Some(Action::Compose),
        Event::Menu(id) => menu(status).activate(id),
        _ => None, // wheel, menu opened or closed: nothing
    }
}

/// What a menu or click action starts (None: the tray ends).
fn command(programs: &Programs, action: Action) -> Option<mail_bar::programs::Command> {
    Some(match action {
        Action::Toggle => programs.toggle(),
        Action::Open => programs.open(),
        Action::Compose => programs.compose(),
        Action::Check => programs.check(),
        Action::Settings => programs.settings(),
        Action::QuitMail => programs.quit(),
        Action::Quit => return None,
    })
}

/// Starts a command in the background (stdin closed); a task on the tray's one thread reaps it.
fn start(c: mail_bar::programs::Command) {
    match tokio::process::Command::new(&c.program).args(&c.args).stdin(std::process::Stdio::null()).spawn() {
        Ok(mut child) => {
            tokio::spawn(async move {
                let _ = child.wait().await;
            });
        }
        Err(e) => eprintln!("maprisma-mail bar: {}: {e}", c.program.display()),
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn Error>> {
    let paths = Paths::session();
    mail_bar::i18n::set_language(&paths.language());
    let programs = Programs::session();
    // One tray per session: a second one ends here. It registers with the watcher now and
    // whenever one (re)appears (Plasma or the shell restarted).
    let first = maprisma_kit_tray::Look {
        // Where the icons are when they aren't in the icon theme's search path (a prefix install).
        icon_theme_path: maprisma_kit_tray::bundled_icons(state::icon(Look::Idle)),
        ..look(&Status::default())
    };
    let Some((tray, mut events)) = maprisma_kit_tray::start(TRAY_NAME, first).await? else {
        return Ok(());
    };
    // At login: Mail starts hidden and checks in the background, so the icon shows new mail.
    let mut reader = state::Reader::default();
    if paths.start_in_background(&reader.read(&paths, Path::new("/proc"))) {
        start(programs.background());
    }
    // The window's state every 2 s (a tiny file in memory, read when it changed, and its
    // process in /proc); the language when the settings file changed.
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut settings = mail_bar::stamp::Watch::default();
    settings.changed(&paths.settings()); // read above
    let mut known = Status::default();
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if settings.changed(&paths.settings()) {
                    mail_bar::i18n::set_language(&paths.language());
                }
                known = reader.read(&paths, Path::new("/proc"));
                refresh(&tray, &known).await?;
            }
            Some(event) = events.recv() => {
                let Some(action) = action_of(event, &known) else { continue };
                match command(&programs, action) {
                    Some(c) => start(c),
                    None => return Ok(()),
                }
                // the window answers quickly: look again soon after a click
                tick.reset_after(Duration::from_millis(400));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use maprisma_kit_tray::Kind;

    /// The language is global: tests that switch it or read texts take turns.
    static LANGUAGE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    fn language() -> std::sync::MutexGuard<'static, ()> {
        LANGUAGE.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn menu_entries() {
        let _language = language();
        mail_bar::i18n::set_language("en");
        let m = menu(&Status::default());
        let labels: Vec<&str> = m.children.iter().map(|c| c.label.as_str()).collect();
        assert_eq!(labels, ["Open Maprisma Mail", "Compose", "Check for mail", "Settings…", "", "Quit tray"]);
        assert_eq!(m.find(1).unwrap().action, Some(Action::Open));
        assert_eq!(m.find(2).unwrap().action, Some(Action::Compose));
        assert_eq!(m.find(3).unwrap().action, Some(Action::Check));
        assert_eq!(m.find(4).unwrap().action, Some(Action::Settings));
        assert!(m.find(5).unwrap().separator);
        assert_eq!(m.find(6).unwrap().action, Some(Action::Quit));
        assert!(m.find(99).is_none());
        assert!(m.find(7).is_none(), "no Quit Maprisma Mail while it is closed");
        let running = menu(&Status { running: true, ..Status::default() });
        let labels: Vec<&str> = running.children.iter().map(|c| c.label.as_str()).collect();
        assert_eq!(labels, ["Open Maprisma Mail", "Compose", "Check for mail", "Settings…", "", "Quit Maprisma Mail", "Quit tray"]);
        assert_eq!(running.find(7).unwrap().action, Some(Action::QuitMail));
        mail_bar::i18n::set_language("de");
        assert_eq!(menu(&Status::default()).find(6).unwrap().label, mail_bar::i18n::tr_in(1, "Quit tray"));
        assert_ne!(menu(&Status::default()).find(6).unwrap().label, "Quit tray");
        mail_bar::i18n::set_language("en");
    }

    #[test]
    fn actions_start_the_window() {
        let p = Programs { window: "w".into() };
        let args = |a| command(&p, a).map(|c| c.args.join(" "));
        assert_eq!(args(Action::Toggle).as_deref(), Some("--toggle"));
        assert_eq!(args(Action::Open).as_deref(), Some(""));
        assert_eq!(args(Action::Compose).as_deref(), Some("--compose"));
        assert_eq!(args(Action::Check).as_deref(), Some("--check"));
        assert_eq!(args(Action::Settings).as_deref(), Some("--page settings"));
        assert_eq!(args(Action::QuitMail).as_deref(), Some("--quit"));
        assert_eq!(args(Action::Quit), None);
    }

    #[test]
    fn attention_only_for_a_problem() {
        assert_eq!(sni_status(Look::Problem).as_str(), "NeedsAttention");
        for l in [Look::Idle, Look::Unread, Look::Closed] {
            assert_eq!(sni_status(l).as_str(), "Active");
        }
    }

    #[test]
    fn the_shared_menu_mirrors_the_apps() {
        let _language = language();
        for status in [Status::default(), Status { running: true, ..Status::default() }] {
            let ours = menu(&status);
            let shown = menu_of(&ours);
            assert_eq!(shown.id, 0);
            let expected: Vec<(i32, String, bool, Kind)> = ours
                .children
                .iter()
                .map(|c| (c.id, c.label.clone(), true, if c.separator { Kind::Separator } else { Kind::Normal }))
                .collect();
            let entries: Vec<(i32, String, bool, Kind)> = shown.children.iter().map(|c| (c.id, c.label.clone(), c.enabled, c.kind.clone())).collect();
            assert_eq!(entries, expected);
        }
    }

    #[test]
    fn clicks_map_to_the_same_actions() {
        let closed = Status::default();
        let running = Status { running: true, ..Status::default() };
        assert_eq!(action_of(Event::Activate { x: 0, y: 0 }, &closed), Some(Action::Toggle));
        assert_eq!(action_of(Event::SecondaryActivate { x: 0, y: 0 }, &closed), Some(Action::Compose));
        assert_eq!(action_of(Event::Menu(1), &closed), Some(Action::Open));
        assert_eq!(action_of(Event::Menu(2), &closed), Some(Action::Compose));
        assert_eq!(action_of(Event::Menu(3), &closed), Some(Action::Check));
        assert_eq!(action_of(Event::Menu(4), &closed), Some(Action::Settings));
        assert_eq!(action_of(Event::Menu(6), &closed), Some(Action::Quit));
        assert_eq!(action_of(Event::Menu(7), &running), Some(Action::QuitMail));
        assert_eq!(action_of(Event::Menu(7), &closed), None, "not shown while Mail is closed");
        assert_eq!(action_of(Event::Menu(5), &closed), None);
        assert_eq!(action_of(Event::Menu(99), &closed), None);
        assert_eq!(action_of(Event::MenuOpened(0), &closed), None);
    }

    #[test]
    fn the_look_follows_the_state() {
        let _language = language();
        let l = look(&Status::default());
        assert_eq!(l.id, "maprisma-mail");
        assert_eq!((l.title.clone(), l.tooltip_title.clone()), (tr("Maprisma Mail"), tr("Maprisma Mail")));
        assert_eq!(l.icon_name, state::icon(Look::Closed));
        assert_eq!(l.attention_icon_name, state::icon(Look::Problem));
        assert!(l.tooltip_icon.is_empty(), "the tooltip shows the item's icon");
        assert_eq!(l.tooltip_body, state::status_lines(&Status::default()).join("\n"));
        assert_eq!(l.status, maprisma_kit_tray::Status::Active);
        let mut s = Status { running: true, unread: 3, accounts: 1, accounts_ok: true };
        let l = look(&s);
        assert_eq!((l.icon_name.as_str(), l.status), (state::icon(Look::Unread), maprisma_kit_tray::Status::Active));
        s.accounts_ok = false;
        let l = look(&s);
        assert_eq!((l.icon_name.as_str(), l.status), (state::icon(Look::Problem), maprisma_kit_tray::Status::NeedsAttention));
    }
}
