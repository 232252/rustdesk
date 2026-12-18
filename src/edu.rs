//! Education-edition policy: the application identity, the enforced options and
//! the administrator password that gates the local UI, uninstall and service stop.
//!
//! The password hashing helpers are platform independent so they can be tested on
//! any host; everything that touches the machine (registry, uninstall) is
//! Windows-only and keeps the stock behaviour on every other platform.
//!
//! Some entry points only exist for the Flutter build, so unused ones are expected.
#![allow(dead_code)]

use std::sync::Mutex;

use base::config::keys;
use hbb_common::{
    bail, config,
    rand::{rngs::OsRng, RngCore as _},
    log, ResultType,
};
use sha2::{Digest, Sha256};

/// Identity of the build: installation directory, service name, registry key and
/// configuration directory are all derived from it.
pub const APP_NAME: &str = "EduMedia";
/// Name shown in the window title.
pub const DISPLAY_NAME: &str = "教育多媒体";
/// Only our own uninstall flow may remove the service.
pub const ENV_UNINSTALL_TOKEN: &str = "RUSTDESK_EDU_UNINSTALL";

const SALT_LEN: usize = 16;
const HASH_LEN: usize = 32;
const MIN_PASSWORD_LEN: usize = 4;
/// Ten attempts three seconds apart: the service needs a moment to start listening.
const PASSWORD_SYNC_ATTEMPTS: u32 = 10;

/// Options the local user may never see or change.
const FORCED_BUILTIN_OPTIONS: [(&str, &str); 2] = [
    (keys::OPTION_HIDE_TRAY, "Y"),
    (keys::OPTION_HIDE_STOP_SERVICE, "Y"),
];

static STAGED_INSTALL_PASSWORD: Mutex<Option<String>> = Mutex::new(None);

/// Sets the application identity and the enforced options. Called from
/// `common::global_init()` because the configuration path is named after the app.
pub fn init() {
    #[cfg(windows)]
    {
        *hbb_common::config::APP_NAME.write().unwrap() = APP_NAME.to_owned();
        for (key, value) in FORCED_BUILTIN_OPTIONS {
            force_option(key, value);
        }
        if is_admin_password_set() {
            force_approve_mode();
        }
    }
}

#[cfg(windows)]
fn force_option(key: &str, value: &str) {
    config::BUILTIN_SETTINGS
        .write()
        .unwrap()
        .insert(key.to_owned(), value.to_owned());
    config::HARD_SETTINGS
        .write()
        .unwrap()
        .insert(key.to_owned(), value.to_owned());
}

/// Without a click approval there is no window on the controlled side, which is the
/// whole point of the edition. Only forced while a password exists, so a machine
/// whose password could not be stored still refuses connections instead of popping up.
#[cfg(windows)]
fn force_approve_mode() {
    config::DEFAULT_SETTINGS
        .write()
        .unwrap()
        .insert(keys::OPTION_APPROVE_MODE.to_owned(), "password".to_owned());
    config::HARD_SETTINGS
        .write()
        .unwrap()
        .insert(keys::OPTION_APPROVE_MODE.to_owned(), "password".to_owned());
    config::Config::set_option(
        keys::OPTION_APPROVE_MODE.to_owned(),
        "password".to_owned(),
    );
}

/// The name the UI should show. Falls back to the stock name when `init()` did not
/// run, which keeps development builds on other platforms unchanged.
pub fn display_name() -> String {
    if crate::get_app_name() == APP_NAME {
        DISPLAY_NAME.to_owned()
    } else {
        crate::get_app_name()
    }
}

pub fn is_admin_password_set() -> bool {
    store::read().is_some_and(|(salt, hash)| {
        salt.len() == SALT_LEN && hash.len() == HASH_LEN
    })
}

/// Empty passwords never match, so a missing or truncated storage cannot be
/// unlocked by submitting nothing.
pub fn verify_admin_password(password: &str) -> bool {
    if password.is_empty() {
        return false;
    }
    let Some((salt, hash)) = store::read() else {
        return false;
    };
    if salt.len() != SALT_LEN || hash.len() != HASH_LEN {
        return false;
    }
    ct_eq(&hash_password(&salt, password), &hash)
}

pub fn set_admin_password(password: &str) -> ResultType<()> {
    let password = password.trim();
    if password.chars().count() < MIN_PASSWORD_LEN {
        bail!("The password must be at least {} characters", MIN_PASSWORD_LEN);
    }
    let mut salt = [0u8; SALT_LEN];
    let mut rng = OsRng;
    rng.fill_bytes(&mut salt);
    let hash = hash_password(&salt, password);
    store::write(&hex_encode(&salt), &hex_encode(&hash))?;
    Ok(())
}

pub fn clear_admin_password() -> ResultType<()> {
    store::clear()?;
    Ok(())
}

/// The installer collects the password in its UI and stages it here; the install
/// runs in the same process, so no environment variable or command line is needed.
pub fn stage_install_password(password: &str) {
    if let Ok(mut staged) = STAGED_INSTALL_PASSWORD.lock() {
        *staged = Some(password.trim().to_owned());
    }
}

pub fn take_staged_install_password() -> Option<String> {
    STAGED_INSTALL_PASSWORD
        .lock()
        .ok()
        .and_then(|mut staged| staged.take())
        .filter(|password| !password.is_empty())
}

/// The daemon owns the permanent password, so it is set through IPC. Best effort:
/// on failure the password stays unset, which an administrator can fix from the
/// settings after unlocking the UI.
pub fn apply_connection_password(password: &str) {
    #[cfg(not(target_os = "ios"))]
    {
        // The install script has just started the service, so its IPC endpoint may not
        // accept connections yet. Without a password the daemon refuses every session,
        // so retry instead of giving up on the first attempt.
        let password = password.to_owned();
        std::thread::spawn(move || {
            for attempt in 1..=PASSWORD_SYNC_ATTEMPTS {
                match crate::ipc::set_permanent_password(password.clone()) {
                    Ok(()) => return,
                    Err(err) => {
                        if attempt == PASSWORD_SYNC_ATTEMPTS {
                            log::warn!("Failed to set the permanent password through IPC: {err}");
                        } else {
                            std::thread::sleep(std::time::Duration::from_secs(3));
                        }
                    }
                }
            }
            if !config::Config::set_permanent_password(&password) {
                log::warn!("Failed to store the permanent password");
            }
        });
    }
    #[cfg(target_os = "ios")]
    let _ = password;
}

/// Only reachable after the password was verified by the UI.
pub fn uninstall() -> ResultType<()> {
    #[cfg(windows)]
    fn uninstall_here() -> ResultType<()> {
        // The service-removal CLI refuses to run without this token.
        std::env::set_var(ENV_UNINSTALL_TOKEN, "1");
        crate::platform::uninstall_me(true)
    }
    #[cfg(not(windows))]
    fn uninstall_here() -> ResultType<()> {
        Ok(())
    }
    uninstall_here()
}

pub fn uninstall_token_present() -> bool {
    std::env::var(ENV_UNINSTALL_TOKEN).is_ok_and(|value| value == "1")
}

fn hash_password(salt: &[u8], password: &str) -> [u8; HASH_LEN] {
    let mut hasher = Sha256::new();
    hasher.update(salt);
    hasher.update(password.as_bytes());
    let digest = hasher.finalize();
    let mut hash = [0u8; HASH_LEN];
    hash.copy_from_slice(&digest);
    hash
}

/// Compares without an early exit, so a wrong password does not reveal how much of
/// the stored hash it matched.
fn ct_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut diff = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        diff |= a ^ b;
    }
    diff == 0
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push_str(&format!("{byte:02x}"));
    }
    out
}

fn hex_decode(text: &str) -> Option<Vec<u8>> {
    let text = text.trim();
    if text.is_empty() || text.len() % 2 != 0 {
        return None;
    }
    let mut out = Vec::with_capacity(text.len() / 2);
    let bytes = text.as_bytes();
    for pair in bytes.chunks(2) {
        let hi = (pair[0] as char).to_digit(16)?;
        let lo = (pair[1] as char).to_digit(16)?;
        out.push((hi * 16 + lo) as u8);
    }
    Some(out)
}

/// `HKLM` needs elevation to change, which a student account does not have.
#[cfg(windows)]
mod store {
    use winreg::{enums::*, RegKey};

    const KEY_PATH: &str = "SOFTWARE\\EduMedia";
    const SALT_VALUE: &str = "EduAdminSalt";
    const HASH_VALUE: &str = "EduAdminHash";

    pub(super) fn read() -> Option<(Vec<u8>, Vec<u8>)> {
        let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
        let key = hklm
            .open_subkey_with_flags(KEY_PATH, KEY_READ | KEY_WOW64_64KEY)
            .ok()?;
        let salt = key.get_value::<String, _>(SALT_VALUE).ok()?;
        let hash = key.get_value::<String, _>(HASH_VALUE).ok()?;
        Some((super::hex_decode(&salt)?, super::hex_decode(&hash)?))
    }

    pub(super) fn write(salt: &str, hash: &str) -> std::io::Result<()> {
        let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
        let (key, _) = hklm.create_subkey(KEY_PATH)?;
        key.set_value(SALT_VALUE, &salt)?;
        key.set_value(HASH_VALUE, &hash)
    }

    pub(super) fn clear() -> std::io::Result<()> {
        let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
        let Ok(key) = hklm.open_subkey_with_flags(KEY_PATH, KEY_ALL_ACCESS | KEY_WOW64_64KEY)
        else {
            return Ok(());
        };
        let _ = key.delete_value(SALT_VALUE);
        let _ = key.delete_value(HASH_VALUE);
        Ok(())
    }
}

#[cfg(not(windows))]
mod store {
    pub(super) fn read() -> Option<(Vec<u8>, Vec<u8>)> {
        None
    }

    pub(super) fn write(_salt: &str, _hash: &str) -> std::io::Result<()> {
        Ok(())
    }

    pub(super) fn clear() -> std::io::Result<()> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_hash_depends_on_the_salt() {
        let salt = b"0123456789abcdef";
        let other = b"fedcba9876543210";
        assert_eq!(hash_password(salt, "s3cret"), hash_password(salt, "s3cret"));
        assert_ne!(hash_password(salt, "s3cret"), hash_password(other, "s3cret"));
    }

    #[test]
    fn wrong_and_empty_passwords_do_not_verify() {
        let salt = b"0123456789abcdef";
        let hash = hash_password(salt, "s3cret");
        assert!(ct_eq(&hash_password(salt, "s3cret"), &hash));
        assert!(!ct_eq(&hash_password(salt, "s3cre"), &hash));
        assert!(!ct_eq(&hash_password(salt, ""), &hash));
    }

    #[test]
    fn hex_round_trip_rejects_malformed_input() {
        let bytes = [0x00u8, 0x7f, 0xff];
        assert_eq!(hex_decode(&hex_encode(&bytes)), Some(bytes.to_vec()));
        assert_eq!(hex_decode("abc"), None);
        assert_eq!(hex_decode("zz"), None);
    }
}
