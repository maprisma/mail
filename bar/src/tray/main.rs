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
use std::{collections::HashMap, path::Path, sync::Arc, time::Duration};
use tokio::sync::{Mutex, mpsc};
use zbus::{
    Connection,
    object_server::SignalEmitter,
    zvariant::{OwnedObjectPath, OwnedValue, Value as Variant},
};

type Props = HashMap<String, OwnedValue>;
type Layout = (i32, Props, Vec<OwnedValue>);
type Pixmaps = Vec<(i32, i32, Vec<u8>)>;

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

#[derive(Clone, Debug, PartialEq)]
struct Item {
    id: i32,
    label: String,
    enabled: bool,
    separator: bool,
    children: Vec<Item>,
    action: Option<Action>,
}

impl Item {
    fn find(&self, id: i32) -> Option<&Self> {
        if self.id == id { Some(self) } else { self.children.iter().find_map(|c| c.find(id)) }
    }
}

fn menu(status: &Status) -> Item {
    let item = |id, label: String, action| Item { id, label, enabled: true, separator: false, children: vec![], action };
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

struct State {
    status: Status,
    menu: Item,
    revision: u32,
}
type Shared = Arc<Mutex<State>>;

fn owned<T: Into<Variant<'static>>>(value: T) -> OwnedValue {
    OwnedValue::try_from(value.into()).unwrap()
}

fn properties(item: &Item, names: &[String]) -> Props {
    let mut props = Props::new();
    props.insert("label".into(), owned(item.label.clone()));
    props.insert("enabled".into(), owned(item.enabled));
    props.insert("visible".into(), owned(true));
    if item.separator {
        props.insert("type".into(), owned("separator"));
    }
    if !names.is_empty() {
        props.retain(|key, _| names.contains(key));
    }
    props
}

fn layout(item: &Item, depth: i32, names: &[String]) -> Layout {
    let children = if depth == 0 {
        vec![]
    } else {
        item.children.iter().map(|c| OwnedValue::try_from(Variant::new(layout(c, if depth < 0 { -1 } else { depth - 1 }, names))).unwrap()).collect()
    };
    (item.id, properties(item, names), children)
}

#[derive(Clone)]
struct Menu {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

impl Menu {
    async fn dispatch(&self, id: i32, event: &str) -> bool {
        let s = self.state.lock().await;
        let Some(item) = s.menu.find(id) else { return false };
        if event == "clicked"
            && item.enabled
            && let Some(action) = item.action
        {
            let _ = self.tx.send(action);
        }
        true
    }
}

#[zbus::interface(name = "com.canonical.dbusmenu")]
impl Menu {
    #[zbus(property)]
    fn version(&self) -> u32 {
        3
    }
    #[zbus(property)]
    fn text_direction(&self) -> &str {
        "ltr"
    }
    #[zbus(property)]
    fn status(&self) -> &str {
        "normal"
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> Vec<String> {
        vec![]
    }
    async fn get_layout(&self, parent_id: i32, recursion_depth: i32, property_names: Vec<String>) -> zbus::fdo::Result<(u32, Layout)> {
        let s = self.state.lock().await;
        let item = s.menu.find(parent_id).ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu id".into()))?;
        Ok((s.revision, layout(item, recursion_depth, &property_names)))
    }
    async fn get_group_properties(&self, ids: Vec<i32>, property_names: Vec<String>) -> Vec<(i32, Props)> {
        let s = self.state.lock().await;
        ids.iter().filter_map(|id| s.menu.find(*id).map(|i| (*id, properties(i, &property_names)))).collect()
    }
    async fn get_property(&self, id: i32, name: String) -> zbus::fdo::Result<OwnedValue> {
        let s = self.state.lock().await;
        s.menu.find(id).and_then(|i| properties(i, &[]).remove(&name)).ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu property".into()))
    }
    async fn event(&self, id: i32, event_id: String, _data: OwnedValue, _timestamp: u32) {
        self.dispatch(id, &event_id).await;
    }
    async fn event_group(&self, events: Vec<(i32, String, OwnedValue, u32)>) -> Vec<i32> {
        let mut errors = vec![];
        for (id, event, _, _) in events {
            if !self.dispatch(id, &event).await {
                errors.push(id);
            }
        }
        errors
    }
    async fn about_to_show(&self, _id: i32) -> bool {
        false
    }
    async fn about_to_show_group(&self, ids: Vec<i32>) -> (Vec<i32>, Vec<i32>) {
        let s = self.state.lock().await;
        (vec![], ids.into_iter().filter(|id| s.menu.find(*id).is_none()).collect())
    }
    #[zbus(signal)]
    async fn layout_updated(emitter: &SignalEmitter<'_>, revision: u32, parent: i32) -> zbus::Result<()>;
}

struct Tray {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

/// Where the icons are when they aren't in the icon theme's search path (a prefix install).
fn icon_theme_path() -> String {
    let exe = std::env::current_exe().ok();
    let Some(icons) = exe.as_deref().and_then(std::path::Path::parent).and_then(std::path::Path::parent).map(|p| p.join("share/icons")) else { return String::new() };
    if icons.join(format!("hicolor/scalable/apps/{}.svg", state::icon(Look::Idle))).is_file() { icons.to_string_lossy().into_owned() } else { String::new() }
}

#[zbus::interface(name = "org.kde.StatusNotifierItem")]
impl Tray {
    #[zbus(property)]
    fn category(&self) -> &str {
        "ApplicationStatus"
    }
    #[zbus(property)]
    fn id(&self) -> &str {
        SNI_ID
    }
    /// Starts with "Maprisma" in every language: the KDE "Maprisma Icons" widget picks it up.
    #[zbus(property)]
    fn title(&self) -> String {
        tr("Maprisma Mail")
    }
    /// NeedsAttention while an account has a problem (Plasma shows the icon even when it hides others).
    #[zbus(property)]
    async fn status(&self) -> &str {
        sni_status(state::look(&self.state.lock().await.status))
    }
    #[zbus(property)]
    fn window_id(&self) -> u32 {
        0
    }
    #[zbus(property)]
    async fn icon_name(&self) -> &str {
        state::icon(state::look(&self.state.lock().await.status))
    }
    #[zbus(property)]
    fn icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> String {
        icon_theme_path()
    }
    #[zbus(property)]
    fn overlay_icon_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    fn overlay_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_icon_name(&self) -> &str {
        state::icon(Look::Problem)
    }
    #[zbus(property)]
    fn attention_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_movie_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    async fn tool_tip(&self) -> (String, Pixmaps, String, String) {
        let s = self.state.lock().await;
        (state::icon(state::look(&s.status)).into(), vec![], tr("Maprisma Mail"), state::status_lines(&s.status).join("\n"))
    }
    #[zbus(property)]
    fn item_is_menu(&self) -> bool {
        false
    }
    #[zbus(property)]
    fn menu(&self) -> OwnedObjectPath {
        OwnedObjectPath::try_from("/MenuBar").unwrap()
    }
    fn activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Toggle);
    }
    // Middle click: a new message.
    fn secondary_activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Compose);
    }
    fn context_menu(&self, _x: i32, _y: i32) {} // The host shows the exported menu.
    fn scroll(&self, _delta: i32, _orientation: String) {}
    #[zbus(signal)]
    async fn new_status(emitter: &SignalEmitter<'_>, status: &str) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_tool_tip(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_icon(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// The SNI status of a look: a problem asks for attention, the rest is active.
fn sni_status(look: Look) -> &'static str {
    if look == Look::Problem { "NeedsAttention" } else { "Active" }
}

/// Shows [status] (or the same again in a new language): icon, tooltip, menu.
async fn refresh(state: &Shared, connection: &Connection, status: Status, language_changed: bool) -> zbus::Result<()> {
    let mut s = state.lock().await;
    let menu = menu(&status);
    if s.menu != menu {
        s.menu = menu;
        s.revision += 1;
        Menu::layout_updated(&SignalEmitter::new(connection, "/MenuBar")?, s.revision, 0).await?;
    }
    let before = state::look(&s.status);
    let after = state::look(&status);
    let changed = s.status != status;
    s.status = status;
    drop(s);
    let emitter = SignalEmitter::new(connection, "/StatusNotifierItem")?;
    if before != after {
        Tray::new_icon(&emitter).await?;
        Tray::new_status(&emitter, sni_status(after)).await?;
    }
    if changed || language_changed {
        Tray::new_tool_tip(&emitter).await?;
    }
    Ok(())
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

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let paths = Paths::session();
    mail_bar::i18n::set_language(&paths.language());
    let programs = Programs::session();
    let state = Arc::new(Mutex::new(State { status: Status::default(), menu: menu(&Status::default()), revision: 1 }));
    let (tx, mut rx) = mpsc::unbounded_channel();
    let connection = zbus::connection::Builder::session()?
        .serve_at("/StatusNotifierItem", Tray { state: state.clone(), tx: tx.clone() })?
        .serve_at("/MenuBar", Menu { state: state.clone(), tx })?
        .build()
        .await?;
    // One tray per session: a second one ends here (Builder::name would queue the request).
    match connection.request_name_with_flags(TRAY_NAME, zbus::fdo::RequestNameFlags::DoNotQueue.into()).await {
        Ok(_) => (),
        Err(zbus::Error::NameTaken) => return Ok(()),
        Err(error) => return Err(error.into()),
    }
    // Register with the watcher, again whenever it changes (Plasma or the shell restarted).
    let watcher_connection = connection.clone();
    tokio::spawn(async move {
        let mut registered = String::new();
        loop {
            let owner = match zbus::fdo::DBusProxy::new(&watcher_connection).await {
                Ok(p) => p.get_name_owner("org.kde.StatusNotifierWatcher".try_into().unwrap()).await.map(|s| s.to_string()).unwrap_or_default(),
                Err(_) => String::new(),
            };
            if owner.is_empty() {
                registered.clear();
            } else if owner != registered
                && let Ok(proxy) = zbus::Proxy::new(&watcher_connection, owner.as_str(), "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher").await
                && proxy.call::<_, _, ()>("RegisterStatusNotifierItem", &(watcher_connection.unique_name().unwrap().as_str(),)).await.is_ok()
            {
                registered = owner;
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    });
    // At login: Mail starts hidden and checks in the background, so the icon shows new mail.
    if paths.start_in_background(&state::read(&paths, Path::new("/proc"))) {
        programs.background().spawn_logged();
    }
    // The window's state every 2 s (a tiny file in memory, and its process in /proc).
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut language = mail_bar::i18n::current();
    loop {
        tokio::select! {
            _ = tick.tick() => {
                mail_bar::i18n::set_language(&paths.language());
                let now = mail_bar::i18n::current();
                let language_changed = now != language;
                language = now;
                refresh(&state, &connection, state::read(&paths, Path::new("/proc")), language_changed).await?;
            }
            Some(action) = rx.recv() => {
                match command(&programs, action) {
                    Some(c) => c.spawn_logged(),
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

    #[test]
    fn menu_entries() {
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
        assert_eq!(sni_status(Look::Problem), "NeedsAttention");
        for l in [Look::Idle, Look::Unread, Look::Closed] {
            assert_eq!(sni_status(l), "Active");
        }
    }

    #[test]
    fn dbus_layout() {
        let m = menu(&Status::default());
        assert_eq!(Variant::new(layout(&m, -1, &[])).value_signature().to_string(), "(ia{sv}av)");
        assert!(layout(&m, 0, &[]).2.is_empty());
        assert_eq!(layout(&m, 1, &[]).2.len(), 6);
        assert_eq!(properties(m.find(1).unwrap(), &["label".into()]).len(), 1);
    }

    #[tokio::test]
    async fn menu_events() {
        let state = Arc::new(Mutex::new(State { status: Status::default(), menu: menu(&Status::default()), revision: 1 }));
        let (tx, mut rx) = mpsc::unbounded_channel();
        let m = Menu { state, tx };
        m.event(2, "clicked".into(), owned(0i32), 0).await;
        assert_eq!(rx.try_recv().unwrap(), Action::Compose);
        m.event(3, "hovered".into(), owned(0i32), 0).await;
        assert!(rx.try_recv().is_err());
        assert_eq!(m.event_group(vec![(99, "clicked".into(), owned(0i32), 0), (3, "clicked".into(), owned(0i32), 0)]).await, vec![99]);
        assert_eq!(rx.try_recv().unwrap(), Action::Check);
    }

    #[tokio::test]
    async fn clicks() {
        let state = Arc::new(Mutex::new(State { status: Status::default(), menu: menu(&Status::default()), revision: 1 }));
        let (tx, mut rx) = mpsc::unbounded_channel();
        let t = Tray { state: state.clone(), tx };
        t.activate(0, 0);
        assert_eq!(rx.try_recv().unwrap(), Action::Toggle);
        t.secondary_activate(0, 0);
        assert_eq!(rx.try_recv().unwrap(), Action::Compose);
        assert_eq!(t.icon_name().await, state::icon(Look::Closed));
        state.lock().await.status = Status { running: true, unread: 3, accounts: 1, accounts_ok: true };
        assert_eq!(t.icon_name().await, state::icon(Look::Unread));
        assert_eq!(t.status().await, "Active");
        state.lock().await.status.accounts_ok = false;
        assert_eq!(t.icon_name().await, state::icon(Look::Problem));
        assert_eq!(t.status().await, "NeedsAttention");
    }
}
