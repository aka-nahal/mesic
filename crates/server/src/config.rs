//! Configuration from environment variables.
use mesic_core::Tier;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct Config {
    pub music_dir: PathBuf,
    pub data_dir: PathBuf,
    pub port: u16,
    /// Public base URL without trailing slash (used for absolute stream URLs); empty = relative URLs.
    pub public_url: String,
    pub jwt_secret: Vec<u8>,
    pub stream_key: Vec<u8>,
    pub admin_user: Option<String>,
    pub admin_password: Option<String>,
    pub transcode_workers: usize,
    /// Tiers pre-built by the background job (the `prebuild_tiers` setting overrides this at runtime).
    pub prebuild_tiers: Vec<Tier>,
    pub ffmpeg: String,
}

fn env(k: &str) -> Option<String> {
    std::env::var(k).ok().filter(|v| !v.trim().is_empty())
}

/// Parses a comma list like "normal,high" (unknown names and `original` are ignored).
pub fn parse_tiers(s: &str) -> Vec<Tier> {
    s.split(',')
        .filter_map(|t| {
            serde_json::from_value(serde_json::Value::String(t.trim().to_lowercase())).ok()
        })
        .filter(|t| *t != Tier::Original)
        .collect()
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let data_dir = PathBuf::from(env("DATA_DIR").unwrap_or_else(|| "/data".into()));
        let music_dir = PathBuf::from(env("MUSIC_DIR").unwrap_or_else(|| "/music".into()));
        std::fs::create_dir_all(&data_dir)?;
        check_dirs(&music_dir, &data_dir)?;
        Ok(Config {
            music_dir,
            port: env("PORT").map(|p| p.parse()).transpose()?.unwrap_or(8080),
            public_url: env("PUBLIC_URL")
                .unwrap_or_default()
                .trim_end_matches('/')
                .to_string(),
            jwt_secret: secret(&data_dir, "JWT_SECRET", "jwt_secret")?,
            stream_key: secret(&data_dir, "STREAM_SIGNING_KEY", "stream_signing_key")?,
            admin_user: env("ADMIN_USER"),
            admin_password: env("ADMIN_PASSWORD"),
            transcode_workers: env("TRANSCODE_WORKERS")
                .map(|p| p.parse())
                .transpose()?
                .unwrap_or(1),
            prebuild_tiers: parse_tiers(&env("PREBUILD_TIERS").unwrap_or_else(|| "normal".into())),
            ffmpeg: env("FFMPEG_PATH").unwrap_or_else(|| "ffmpeg".into()),
            data_dir,
        })
    }

    /// Config for tests: everything under `dir`, fixed secrets.
    #[cfg(test)]
    pub fn for_test(dir: &Path) -> Self {
        Config {
            music_dir: dir.join("music"),
            data_dir: dir.join("data"),
            port: 0,
            public_url: String::new(),
            jwt_secret: b"test-jwt".to_vec(),
            stream_key: b"test-stream".to_vec(),
            admin_user: None,
            admin_password: None,
            transcode_workers: 0,
            prebuild_tiers: vec![Tier::Normal],
            ffmpeg: "ffmpeg".into(),
        }
    }

    /// Roots scanned for music: MUSIC_DIR and DATA_DIR/uploads.
    pub fn scan_roots(&self) -> Vec<PathBuf> {
        vec![self.music_dir.clone(), self.uploads_dir()]
    }
    pub fn uploads_dir(&self) -> PathBuf {
        self.data_dir.join("uploads")
    }
    /// Files deleted in the admin file manager (never scanned).
    pub fn trash_dir(&self) -> PathBuf {
        self.data_dir.join("trash")
    }
    pub fn covers_dir(&self) -> PathBuf {
        self.data_dir.join("covers")
    }
    pub fn transcodes_dir(&self) -> PathBuf {
        self.data_dir.join("transcodes")
    }
}

/// Refuses a DATA_DIR inside MUSIC_DIR: the database and transcodes would trigger endless
/// rescans and transcodes would be indexed as tracks.
pub fn check_dirs(music_dir: &Path, data_dir: &Path) -> anyhow::Result<()> {
    let abs = |p: &Path| {
        std::fs::canonicalize(p)
            .unwrap_or_else(|_| std::path::absolute(p).unwrap_or_else(|_| p.to_path_buf()))
    };
    let (m, d) = (abs(music_dir), abs(data_dir));
    anyhow::ensure!(
        !d.starts_with(&m),
        "DATA_DIR ({}) must not be inside MUSIC_DIR ({}): choose a separate folder",
        d.display(),
        m.display()
    );
    Ok(())
}

/// Env value, else a random secret persisted (0600) in DATA_DIR.
fn secret(data_dir: &Path, var: &str, file: &str) -> anyhow::Result<Vec<u8>> {
    if let Some(v) = env(var) {
        return Ok(v.into_bytes());
    }
    let path = data_dir.join(file);
    if let Ok(v) = std::fs::read_to_string(&path) {
        if !v.trim().is_empty() {
            return Ok(v.trim().as_bytes().to_vec());
        }
    }
    let v = crate::auth::random_token(32);
    std::fs::write(&path, &v)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(v.into_bytes())
}

#[cfg(test)]
mod tests {
    #[test]
    fn data_dir_inside_music_dir_is_refused() {
        let t = tempfile::tempdir().unwrap();
        let music = t.path().join("music");
        std::fs::create_dir_all(music.join("_data")).unwrap();
        assert!(super::check_dirs(&music, &music.join("_data")).is_err());
        assert!(super::check_dirs(&music, &music).is_err());
        assert!(super::check_dirs(&music, &t.path().join("data")).is_ok());
    }
}
