//! Where the per-device download key lives.
//!
//! Desktop and iOS: the OS keychain (Keychain, Credential Manager, Secret Service) via `keyring`.
//! Android, or a desktop with no keychain service running: the key is AES-GCM-wrapped with a
//! random device secret kept in the app's private data folder.
//! shortcut: the wrapped-file fallback only keeps the key out of plain files; anyone who can
//! read the app's private folder (root, a device backup) can unwrap it. The proper Android fix
//! is the Android Keystore through a small JNI/Kotlin plugin.
use std::path::PathBuf;

use aes_gcm::{
    aead::{Aead, KeyInit},
    Aes256Gcm, Nonce,
};

use crate::mcache::random_bytes;

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "ios", windows))]
const SERVICE: &str = "app.mesic.player";
#[cfg(any(target_os = "linux", target_os = "macos", target_os = "ios", windows))]
const ACCOUNT: &str = "download-key";

pub struct KeyStore {
    dir: PathBuf,
    use_os: bool,
}

impl KeyStore {
    /// `dir`: app-private folder for the fallback. `use_os`: try the OS keychain first.
    pub fn new(dir: PathBuf, use_os: bool) -> Self {
        KeyStore { dir, use_os }
    }

    /// The stored key (the keychain's first).
    #[cfg(test)]
    pub fn get(&self) -> Option<String> {
        self.candidates().into_iter().next()
    }

    /// Every stored key, keychain first. Normally one; a stale keychain entry can sit next to a
    /// newer wrapped-file key, so the caller picks the one the server issued last.
    pub fn candidates(&self) -> Vec<String> {
        let os = if self.use_os { os::get() } else { None };
        os.into_iter().chain(self.file_key()).collect()
    }

    fn file_key(&self) -> Option<String> {
        let secret = std::fs::read(self.dir.join("device.secret")).ok()?;
        let blob = std::fs::read(self.dir.join("dlkey.bin")).ok()?;
        let (nonce, ct) = blob.split_at_checked(12)?;
        let plain = Aes256Gcm::new_from_slice(&secret).ok()?.decrypt(Nonce::from_slice(nonce), ct).ok()?;
        String::from_utf8(plain).ok()
    }

    pub fn set(&self, key: &str) -> Result<(), String> {
        if self.use_os {
            match os::set(key) {
                Ok(()) => {
                    let _ = std::fs::remove_file(self.dir.join("dlkey.bin"));
                    return Ok(());
                }
                Err(e) => {
                    eprintln!("keychain unavailable ({e}); using the wrapped-file fallback");
                    os::delete(); // an older key left there would shadow the new one
                }
            }
        }
        let path = self.dir.join("device.secret");
        let secret = match std::fs::read(&path) {
            Ok(s) if s.len() == 32 => s,
            _ => {
                let s = random_bytes::<32>().to_vec();
                write_private(&path, &s)?;
                s
            }
        };
        let nonce = random_bytes::<12>();
        let ct = Aes256Gcm::new_from_slice(&secret)
            .map_err(|e| e.to_string())?
            .encrypt(Nonce::from_slice(&nonce), key.as_bytes())
            .map_err(|e| e.to_string())?;
        write_private(&self.dir.join("dlkey.bin"), &[&nonce[..], &ct].concat())
    }

    pub fn delete(&self) {
        if self.use_os {
            os::delete();
        }
        let _ = std::fs::remove_file(self.dir.join("dlkey.bin"));
    }
}

/// Writes a file only the app's user can read: created 0600 (never readable by others, not even
/// briefly), and an existing file is narrowed to 0600 before the new data goes in.
fn write_private(path: &std::path::Path, data: &[u8]) -> Result<(), String> {
    use std::io::Write;
    let mut o = std::fs::OpenOptions::new();
    o.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        o.mode(0o600);
        if path.exists() {
            std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)).map_err(|e| e.to_string())?;
        }
    }
    o.open(path).and_then(|mut f| f.write_all(data)).map_err(|e| e.to_string())
}

/// Of the stored keys, the one with fingerprint `want` (the key the server issued last);
/// otherwise the first.
pub fn pick_key(candidates: Vec<String>, want: Option<&str>, fingerprint: impl Fn(&str) -> String) -> Option<String> {
    let i = want.and_then(|w| candidates.iter().position(|k| fingerprint(k) == w)).unwrap_or(0);
    candidates.into_iter().nth(i)
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "ios", windows))]
mod os {
    use super::{ACCOUNT, SERVICE};
    fn entry() -> keyring::Result<keyring::Entry> {
        keyring::Entry::new(SERVICE, ACCOUNT)
    }
    pub fn get() -> Option<String> {
        entry().and_then(|e| e.get_password()).ok()
    }
    pub fn set(k: &str) -> keyring::Result<()> {
        entry()?.set_password(k)
    }
    pub fn delete() {
        let _ = entry().and_then(|e| e.delete_credential());
    }
}

#[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "ios", windows)))]
mod os {
    pub fn get() -> Option<String> {
        None
    }
    pub fn set(_: &str) -> Result<(), &'static str> {
        Err("no OS keychain on this platform")
    }
    pub fn delete() {}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fallback_wraps_key() {
        let dir = crate::mcache::tests::tmp("k");
        let dir = dir.parent().unwrap().to_path_buf();
        let ks = KeyStore::new(dir.clone(), false);
        assert_eq!(ks.get(), None);
        ks.set("secret-key-123").unwrap();
        assert_eq!(ks.get().as_deref(), Some("secret-key-123"));
        let raw = std::fs::read(dir.join("dlkey.bin")).unwrap();
        assert!(!raw.windows(6).any(|w| w == b"secret"), "key must not be stored in plain text");
        ks.delete();
        assert_eq!(ks.get(), None);
    }

    #[cfg(unix)]
    #[test]
    fn private_files_are_0600() {
        use std::os::unix::fs::PermissionsExt;
        let p = crate::mcache::tests::tmp("priv");
        write_private(&p, b"x").unwrap();
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).unwrap();
        write_private(&p, b"yy").unwrap();
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        assert_eq!(std::fs::read(&p).unwrap(), b"yy");
    }

    /// A stale keychain key (K1) next to the newer wrapped-file key (K2): the server's latest wins.
    #[test]
    fn picks_the_servers_latest_key() {
        let fp = |k: &str| format!("fp-{k}");
        let c = || vec!["K1".to_string(), "K2".to_string()];
        assert_eq!(pick_key(c(), Some("fp-K2"), fp).as_deref(), Some("K2"));
        assert_eq!(pick_key(c(), None, fp).as_deref(), Some("K1"));
        assert_eq!(pick_key(c(), Some("fp-K9"), fp).as_deref(), Some("K1"));
        assert_eq!(pick_key(vec![], Some("fp-K2"), fp), None);
    }
}
