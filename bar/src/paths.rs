//! Where Maprisma Mail keeps what the bar reads (as the core's paths.dart and bar_state.dart):
//! the settings (`$XDG_CONFIG_HOME/maprisma-mail/settings.json`, for the language) and the
//! window's state for the icon (`$XDG_RUNTIME_DIR/maprisma-mail/state.json`).
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub config: PathBuf,
    /// None without an absolute XDG_RUNTIME_DIR (the window then writes no state: plain icon).
    pub runtime: Option<PathBuf>,
}

impl Paths {
    /// From an environment lookup (XDG_* when absolute, else the defaults under HOME).
    pub fn from(env: impl Fn(&str) -> Option<String>) -> Self {
        let home = PathBuf::from(env("HOME").unwrap_or_else(|| "/".into()));
        let config = match env("XDG_CONFIG_HOME") {
            Some(v) if Path::new(&v).is_absolute() => PathBuf::from(v),
            _ => home.join(".config"),
        };
        let runtime = env("XDG_RUNTIME_DIR").filter(|v| Path::new(v).is_absolute()).map(|v| PathBuf::from(v).join("maprisma-mail"));
        Paths { config: config.join("maprisma-mail"), runtime, home }
    }

    pub fn session() -> Self {
        Self::from(|k| std::env::var(k).ok())
    }

    pub fn settings(&self) -> PathBuf {
        self.config.join("settings.json")
    }

    /// The window's state file, if there is a runtime folder.
    pub fn state(&self) -> Option<PathBuf> {
        self.runtime.as_ref().map(|r| r.join("state.json"))
    }

    /// Settings › Keep checking for mail when the window is closed (on when missing or broken).
    pub fn keep_running(&self) -> bool {
        std::fs::read_to_string(self.settings())
            .ok()
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .and_then(|v| v.get("keep_running").and_then(|k| k.as_bool()))
            .unwrap_or(true)
    }

    /// Mail has an account to check: the backend's accounts.json (in Mail's own folder) lists one
    /// with an address that is not pending. Without one Mail would start on its setup page, which
    /// a hidden start would hide.
    pub fn has_accounts(&self) -> bool {
        let Ok(text) = std::fs::read_to_string(self.config.join("omamail/accounts.json")) else { return false };
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else { return false };
        v.get("accounts").and_then(|a| a.as_array()).is_some_and(|list| {
            list.iter().any(|a| a.get("email").and_then(|e| e.as_str()).is_some_and(|e| !e.trim().is_empty()) && a.get("pending").and_then(|p| p.as_bool()) != Some(true))
        })
    }

    /// The bar starts Mail hidden (once, when the bar starts at login): it is not running, it is
    /// set to keep checking in the background, and there is an account to check.
    pub fn start_in_background(&self, status: &crate::state::Status) -> bool {
        !status.running && self.keep_running() && self.has_accounts()
    }

    /// The language setting (`auto` when missing or broken).
    pub fn language(&self) -> String {
        std::fs::read_to_string(self.settings())
            .ok()
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .and_then(|v| v.get("language").and_then(|l| l.as_str()).map(str::to_string))
            .unwrap_or_else(|| "auto".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xdg_and_defaults() {
        let p = Paths::from(|k| match k {
            "HOME" => Some("/home/u".into()),
            "XDG_CONFIG_HOME" => Some("relative".into()),
            "XDG_RUNTIME_DIR" => Some("/run/user/1000".into()),
            _ => None,
        });
        assert_eq!(p.settings(), PathBuf::from("/home/u/.config/maprisma-mail/settings.json"));
        assert_eq!(p.state(), Some(PathBuf::from("/run/user/1000/maprisma-mail/state.json")));
        let none = Paths::from(|k| if k == "XDG_RUNTIME_DIR" { Some("run".into()) } else { None });
        assert_eq!(none.state(), None, "a relative runtime folder is not used");
    }

    #[test]
    fn language_setting() {
        let dir = std::env::temp_dir().join(format!("mail-bar-paths-{}", std::process::id()));
        let p = Paths { home: dir.clone(), config: dir.clone(), runtime: None };
        assert_eq!(p.language(), "auto");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(p.settings(), r#"{"language": "nl", "window_size": [1, 2]}"#).unwrap();
        assert_eq!(p.language(), "nl");
        std::fs::write(p.settings(), "{broken").unwrap();
        assert_eq!(p.language(), "auto");
        assert!(p.keep_running(), "on when broken");
        let closed = crate::state::Status::default();
        assert!(!p.start_in_background(&closed), "no account yet");
        std::fs::create_dir_all(dir.join("omamail")).unwrap();
        std::fs::write(dir.join("omamail/accounts.json"), "{}").unwrap();
        assert!(!p.start_in_background(&closed), "an empty registry has no account");
        std::fs::write(dir.join("omamail/accounts.json"), r#"{"version":1,"accounts":[{"email":"a@b.c","pending":true}]}"#).unwrap();
        assert!(!p.start_in_background(&closed), "only a pending one");
        std::fs::write(dir.join("omamail/accounts.json"), r#"{"version":1,"accounts":[{"email":"a@b.c","provider":"imap"}],"activeId":""}"#).unwrap();
        assert!(p.start_in_background(&closed));
        assert!(!p.start_in_background(&crate::state::Status { running: true, ..closed.clone() }), "already running");
        std::fs::write(p.settings(), r#"{"keep_running": false}"#).unwrap();
        assert!(!p.keep_running());
        assert!(!p.start_in_background(&closed), "switched off");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
