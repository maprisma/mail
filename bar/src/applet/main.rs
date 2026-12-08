//! maprisma-mail-applet: Maprisma Mail's icon in the COSMIC panel (KDE and Hyprland have the
//! tray). Minimal on purpose: the icon shows the window's state (plain, unread with the count,
//! an account's problem) and a click toggles the window (`maprisma-mail --toggle`).
use mail_bar::APP_ID;
use mail_bar::paths::Paths;
use mail_bar::programs::Programs;
use mail_bar::state::{self, Status};
use std::path::Path;
use std::sync::LazyLock;
use std::time::Duration;

use cosmic::app::{Core, Task};
use cosmic::applet::cosmic_panel_config::PanelAnchor;
use cosmic::iced::{Alignment, Subscription};
use cosmic::widget::{Id, autosize, button, icon, row, text};
use cosmic::{Element, theme};

static AUTOSIZE_ID: LazyLock<Id> = LazyLock::new(|| Id::new("mail-autosize"));

fn main() -> cosmic::iced::Result {
    cosmic::applet::run::<Applet>(())
}

#[derive(Default)]
struct Applet {
    core: Core,
    status: Status,
}

#[derive(Debug, Clone)]
enum Message {
    Toggle,
    Status(Status),
}

/// The window's state every 2 s (a tiny file in memory, read when it changed, and its process in
/// /proc); the language when the settings file changed. Sent on only when something changed.
fn watch() -> Subscription<Message> {
    Subscription::run(|| {
        cosmic::iced::stream::channel(8, |mut output: cosmic::iced::futures::channel::mpsc::Sender<Message>| async move {
            let paths = Paths::session();
            let mut reader = state::Reader::default();
            let mut settings = mail_bar::stamp::Watch::default();
            let mut last: Option<Status> = None;
            loop {
                let language_changed = settings.changed(&paths.settings());
                if language_changed {
                    mail_bar::i18n::set_language(&paths.language());
                }
                let status = reader.read(&paths, Path::new("/proc"));
                if (language_changed || last.as_ref() != Some(&status)) && output.try_send(Message::Status(status.clone())).is_ok() {
                    last = Some(status);
                }
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        })
    })
}

impl cosmic::Application for Applet {
    type Executor = cosmic::SingleThreadExecutor;
    type Flags = ();
    type Message = Message;
    const APP_ID: &'static str = APP_ID;

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn init(core: Core, _flags: ()) -> (Self, Task<Message>) {
        // At login: Mail starts hidden and checks in the background, so the icon shows new mail.
        let paths = mail_bar::paths::Paths::session();
        if paths.start_in_background(&state::read(&paths, std::path::Path::new("/proc"))) {
            Programs::session().background().spawn_logged();
        }
        (Self { core, ..Default::default() }, Task::none())
    }

    fn subscription(&self) -> Subscription<Message> {
        watch()
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Toggle => Programs::session().toggle().spawn_logged(),
            Message::Status(status) => self.status = status,
        }
        Task::none()
    }

    fn view(&self) -> Element<'_, Message> {
        let horizontal = matches!(self.core.applet.anchor, PanelAnchor::Top | PanelAnchor::Bottom);
        let padding = self.core.applet.suggested_padding(true).0;
        let size = self.core.applet.suggested_size(true).0;
        let bar_icon = icon::from_name(state::icon(state::look(&self.status))).size(size).symbolic(true).icon();
        let badge = state::badge(&self.status);
        let content: Element<Message> = if badge.is_empty() {
            bar_icon.into()
        } else {
            row![bar_icon, text::caption(badge)].spacing(2).align_y(Alignment::Center).into()
        };
        let button = button::custom(content)
            .padding(if horizontal { [0, padding] } else { [padding, 0] })
            .on_press_down(Message::Toggle)
            .class(theme::Button::AppletIcon);
        autosize::autosize(cosmic::widget::tooltip(button, text::body(state::status_lines(&self.status).join("\n")), cosmic::widget::tooltip::Position::Bottom), AUTOSIZE_ID.clone()).into()
    }

    fn style(&self) -> Option<cosmic::iced::theme::Style> {
        Some(cosmic::applet::style())
    }
}
