use std::ffi::OsString;
use std::fs;
use std::path::PathBuf;

use anyhow::{Context, Result};

pub const GHR_HOME_ENV: &str = "GHR_HOME";

#[derive(Debug, Clone)]
pub struct Paths {
    pub root: PathBuf,
    pub config_path: PathBuf,
    pub db_path: PathBuf,
    pub log_path: PathBuf,
    pub state_path: PathBuf,
}

impl Paths {
    pub fn resolve(config_path: Option<PathBuf>) -> Result<Self> {
        let root = ghr_home(std::env::var_os(GHR_HOME_ENV), dirs::home_dir())?;
        Ok(Self::with_root(root, config_path))
    }

    fn with_root(root: PathBuf, config_path: Option<PathBuf>) -> Self {
        let config_path = config_path.unwrap_or_else(|| root.join("config.toml"));
        let db_path = root.join("ghr.db");
        let log_path = root.join("ghr.log");
        let state_path = root.join("state.toml");

        Self {
            root,
            config_path,
            db_path,
            log_path,
            state_path,
        }
    }

    pub fn ensure(&self) -> Result<()> {
        fs::create_dir_all(&self.root)
            .with_context(|| format!("failed to create {}", self.root.display()))?;
        if let Some(parent) = self.config_path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("failed to create {}", parent.display()))?;
        }
        Ok(())
    }
}

fn ghr_home(env_value: Option<OsString>, home_dir: Option<PathBuf>) -> Result<PathBuf> {
    if let Some(root) = env_value.filter(|value| !value.is_empty()) {
        return Ok(PathBuf::from(root));
    }
    let home = home_dir.context("could not locate home directory")?;
    Ok(home.join(".ghr"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(name: &str) -> PathBuf {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("system time")
            .as_nanos();
        std::env::temp_dir().join(format!(
            "ghr-dirs-test-{name}-{}-{unique}",
            std::process::id()
        ))
    }

    #[test]
    fn ghr_home_defaults_to_dot_ghr_in_home_directory() {
        let home = PathBuf::from("/home/alice");

        assert_eq!(
            ghr_home(None, Some(home.clone())).expect("root"),
            home.join(".ghr")
        );
        assert_eq!(
            ghr_home(Some(OsString::new()), Some(home.clone())).expect("root"),
            home.join(".ghr")
        );
        assert!(ghr_home(None, None).is_err());
    }

    #[test]
    fn ghr_home_env_overrides_home_directory() {
        let root = temp_root("env");

        assert_eq!(
            ghr_home(
                Some(root.clone().into_os_string()),
                Some(PathBuf::from("/home/alice"))
            )
            .expect("root"),
            root
        );
        assert_eq!(
            ghr_home(Some(root.clone().into_os_string()), None).expect("root"),
            root
        );
    }

    #[test]
    fn paths_live_under_ghr_home_and_config_flag_overrides_config_only() {
        let root = temp_root("paths");
        let paths = Paths::with_root(root.clone(), None);

        assert_eq!(paths.root, root);
        assert_eq!(paths.config_path, root.join("config.toml"));
        assert_eq!(paths.db_path, root.join("ghr.db"));
        assert_eq!(paths.log_path, root.join("ghr.log"));
        assert_eq!(paths.state_path, root.join("state.toml"));

        paths.ensure().expect("create ghr home");
        assert!(root.is_dir());

        let config = root.join("elsewhere").join("custom.toml");
        let paths = Paths::with_root(root.clone(), Some(config.clone()));
        assert_eq!(paths.config_path, config);
        assert_eq!(paths.db_path, root.join("ghr.db"));
        paths.ensure().expect("create config parent");
        assert!(root.join("elsewhere").is_dir());

        fs::remove_dir_all(&root).expect("remove temp ghr home");
    }
}
