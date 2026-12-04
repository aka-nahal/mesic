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

    pub fn get(&self) -> Option<String> {
        if self.use_os {
            if let Some(k) = os::get() {
                return Some(k);
            }
        }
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
                Err(e) => eprintln!("keychain unavailable ({e}); using the wrapped-file fallback"),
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

fn write_private(path: &std::path::Path, data: &[u8]) -> Result<(), String> {
    std::fs::write(path, data).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
    }
    Ok(())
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
}
