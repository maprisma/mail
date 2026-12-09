//! Maprisma Mail's bar icon, shared by the COSMIC applet (`maprisma-mail-applet`) and the SNI
//! tray for KDE Plasma and Hyprland (`maprisma-mail-tray`):
//!
//! - [state]: what the icon shows (closed, no unread mail, unread mail, an account's problem),
//!   from the small file the window writes (`$XDG_RUNTIME_DIR/maprisma-mail/state.json`);
//! - [programs]: the commands the icon starts (argv only, never a shell): the window's own
//!   single instance takes `--toggle`, `--compose`, `--check` and `--page settings`.
pub mod i18n;
pub mod paths;
pub mod programs;
/// Re-read a file only after it changed (maprisma-kit-applet's).
pub use maprisma_kit_applet::stamp;
pub mod state;

/// The applet's id (its desktop entry and icon names), as every Maprisma panel applet.
pub const APP_ID: &str = "io.github.ubruckhaus.CosmicMaprismaMail";
/// The tray's own name (one tray per session).
pub const TRAY_NAME: &str = "io.github.ubruckhaus.CosmicMaprismaMail.Tray";
/// The StatusNotifierItem `Id` (Maprisma Settings' `kdeId`, Maprisma Shell's `tray:<id>`).
pub const SNI_ID: &str = "maprisma-mail";
