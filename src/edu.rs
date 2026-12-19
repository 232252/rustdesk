//! Education-edition policy: the application identity, the enforced options and
//! the administrator password that gates the local UI, uninstall and service stop.
//!
//! The password hashing helpers and the policy tables are platform independent so
//! they can be tested on any host; everything that touches the machine (registry,
//! uninstall, service readiness, password provisioning) is Windows-only and keeps
//! the stock behaviour on every other platform.
//!
//! Some entry points only exist for the Flutter build, so unused ones are expected.
#![allow(dead_code)]

use std::{
    collections::HashMap,
    sync::atomic::{AtomicBool, Ordering},
    sync::Mutex,
};

use base::config::keys;
use hbb_common::{
    bail, config, log,
    rand::{rngs::OsRng, RngCore as _},
    ResultType,
};
use sha2::{Digest, Sha256};

/// Identity of the build: installation directory, service name, registry key and
/// configuration directory are all derived from it.
pub const APP_NAME: &str = "EduMedia";
/// Name shown in the window title.
pub const DISPLAY_NAME: &str = "教育多媒体";
pub const MIN_PASSWORD_LEN: usize = 6;
const SALT_LEN: usize = 16;
const HASH_LEN: usize = 32;
/// Highest-priority user configuration options written into OVERWRITE_SETTINGS.
/// OVERWRITE_SETTINGS is checked before user configuration and DEFAULT_SETTINGS by
/// Config::get_option, and any key present there also makes UI option writers treat
/// the option as fixed.
pub const FORCED_OVERWRITE_SETTINGS: [(&str, &str); 5] = [
    (keys::OPTION_APPROVE_MODE, "password"),
    (keys::OPTION_VERIFICATION_METHOD, "use-permanent-password"),
    ("allow-hide-cm", "Y"),
    (keys::OPTION_ENABLE_CHECK_UPDATE, "N"),
    (keys::OPTION_ALLOW_AUTO_UPDATE, "N"),
];
/// Built-in options the local user may never see or change.
pub const FORCED_BUILTIN_OPTIONS: [(&str, &str); 2] = [
    (keys::OPTION_HIDE_TRAY, "Y"),
    (keys::OPTION_HIDE_STOP_SERVICE, "Y"),
];
/// Keys that need to stay unreachable from the UI or unprivileged CLI even if a
/// caller bypasses the fixed-flag checks. The service is never stopped from the UI,
/// and the permanent password is provisioned only by the installer.
pub const PROTECTED_OPTIONS: [&str; 10] = [
    keys::OPTION_APPROVE_MODE,
    keys::OPTION_VERIFICATION_METHOD,
    "allow-hide-cm",
    keys::OPTION_ENABLE_CHECK_UPDATE,
    keys::OPTION_ALLOW_AUTO_UPDATE,
    keys::OPTION_HIDE_STOP_SERVICE,
    keys::OPTION_HIDE_TRAY,
    "stop-service",
    "permanent-password",
    "password",
];

/// Password staged by the install page, consumed by install_me in the same process.
static STAGED_INSTALL_PASSWORD: Mutex<Option<String>> = Mutex::new(None);
/// In-memory UI unlock state. Starts locked on every process start; never persisted.
static UI_UNLOCKED: AtomicBool = AtomicBool::new(false);

/// Sets the application identity and the enforced options. Called from
/// `common::global_init()` because the configuration path is named after the app.
pub fn init() {
    #[cfg(windows)]
    {
        *hbb_common::config::APP_NAME.write().unwrap() = APP_NAME.to_owned();
        apply_policy(
            &mut *config::OVERWRITE_SETTINGS.write().unwrap(),
            &mut *config::BUILTIN_SETTINGS.write().unwrap(),
        );
    }
}

/// Applies the enforced option tables to caller-provided maps. Pure so tests can
/// verify the exact keys and values without touching the process globals.
pub fn apply_policy(
    overwrite: &mut HashMap<String, String>,
    builtin: &mut HashMap<String, String>,
) {
    for (key, value) in FORCED_OVERWRITE_SETTINGS {
        overwrite.insert(key.to_owned(), value.to_owned());
    }
    for (key, value) in FORCED_BUILTIN_OPTIONS {
        builtin.insert(key.to_owned(), value.to_owned());
    }
}

/// Re-inserts the forced OVERWRITE_SETTINGS values into a full options map used as
/// the UI cache, so a stale or remote-synced snapshot cannot hide the forced state.
pub fn enforce_policy_in_options(options: &mut HashMap<String, String>) {
    for (key, value) in FORCED_OVERWRITE_SETTINGS {
        options.insert(key.to_owned(), value.to_owned());
    }
}

/// True when the key must remain fixed regardless of who writes to it.
pub fn is_protected_option(key: &str) -> bool {
    PROTECTED_OPTIONS.contains(&key)
}

/// Single policy decision for option writes: protected options can never be changed.
pub fn allows_option_change(key: &str, _value: &str) -> bool {
    !is_protected_option(key)
}

/// Filters a batch applied through try_set_options/main_set_options/set_options.
/// Returns true when the key was rejected, so callers can log the attempt.
pub fn reject_protected_option(key: &str, value: &str) -> bool {
    if allows_option_change(key, value) {
        return false;
    }
    log::info!(
        "blocked option change by education policy, key={}, value={}",
        key,
        value
    );
    true
}

/// Filters a JSON/map batch, removing every protected key. Returns the rejected keys.
pub fn filter_protected_options(map: &mut HashMap<String, String>) -> Vec<String> {
    let mut rejected = Vec::new();
    map.retain(|key, value| {
        if reject_protected_option(key, value) {
            rejected.push(key.clone());
            false
        } else {
            true
        }
    });
    rejected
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

pub fn is_edu_build() -> bool {
    crate::get_app_name() == APP_NAME
}

/// True when the app is acting as the education-edition remote service or UI.
pub fn hide_cm() -> bool {
    hbb_common::password_security::hide_cm()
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

/// Validates the password policy without trimming: leading/trailing spaces are
/// part of the password and mismatches are rejected by the confirmation field.
pub fn validate_password_input(password: &str) -> ResultType<()> {
    if password.chars().count() < MIN_PASSWORD_LEN {
        bail!(
            "The password must be at least {} characters",
            MIN_PASSWORD_LEN
        );
    }
    Ok(())
}

pub fn set_admin_password(password: &str) -> ResultType<()> {
    validate_password_input(password)?;
    set_admin_password_unchecked(password)
}

fn set_admin_password_unchecked(password: &str) -> ResultType<()> {
    if password.is_empty() {
        bail!("The password must not be empty");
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
        *staged = if password.is_empty() {
            None
        } else {
            Some(password.to_owned())
        };
    }
}

pub fn take_staged_install_password() -> Option<String> {
    STAGED_INSTALL_PASSWORD
        .lock()
        .ok()
        .and_then(|mut staged| staged.take())
        .filter(|password| !password.is_empty())
}

/// Returns true after the currently unlocked UI session authenticated with the
/// administrator password. Reset on every process start and whenever the window hides.
pub fn set_ui_unlocked(unlocked: bool) {
    UI_UNLOCKED.store(unlocked, Ordering::SeqCst);
}

pub fn is_ui_unlocked() -> bool {
    UI_UNLOCKED.load(Ordering::SeqCst)
}

/// Explicit exit paths must not terminate the client while the UI is locked.
pub fn can_exit_app() -> bool {
    if !is_admin_password_set() {
        return true;
    }
    is_ui_unlocked()
}

/// True when the local machine has a usable installation for the education edition:
/// exe present, service registered for automatic start and currently running, and
/// the service reports its permanent password as set.
pub fn service_ready() -> bool {
    #[cfg(windows)]
    {
        crate::platform::windows::edu_service_ready()
    }
    #[cfg(not(windows))]
    {
        true
    }
}

/// Check performed before an upgrade install starts. Returns a user-facing reason
/// when the existing installation needs a repair provisioning pass.
pub fn upgrade_needs_repair() -> Option<String> {
    if !is_admin_password_set() {
        return None;
    }
    if !is_edu_build() {
        return None;
    }
    #[cfg(windows)]
    {
        if let Err(reason) = crate::platform::windows::check_edu_service_ready() {
            return Some(reason.to_string());
        }
    }
    None
}

/// Includes the service permanent-password check; used by startup UI to keep the
/// lock page up with a repair hint instead of falling back to passwordless popups.
pub fn ui_ready_requirement() -> Option<String> {
    if !is_admin_password_set() {
        return None;
    }
    upgrade_needs_repair()
}

/// Installer path: set the administrator password and the service permanent password,
/// confirming both with the daemon. Only runs in an elevated process, after the
/// service was created and started by the elevated install script.
pub fn provision_install(password: &str, file_existed_before: bool) -> ResultType<()> {
    #[cfg(windows)]
    {
        if !crate::platform::windows::edu_is_elevated() {
            bail!("Provisioning requires administrator privileges");
        }
        if !file_existed_before {
            validate_password_input(password)?;
            // Write the registry values first. If this fails, nothing was changed.
            set_admin_password(password)?;
        } else {
            // Repair keeps the existing password; it may predate the 6-character
            // rule, so only re-write the stored salt/hash without length checks.
            set_admin_password_unchecked(password)?;
        }
        // The daemon owns the permanent password; set it through IPC with ACK and
        // retry while the freshly started service is still opening its pipe.
        let mut last_err = None;
        for attempt in 1..=PROVISION_ATTEMPTS {
            match crate::ipc::set_permanent_password_with_ack(password.to_owned()) {
                Ok(true) => {
                    if crate::ipc::is_permanent_password_set() {
                        last_err = None;
                        break;
                    }
                    last_err = Some("service did not report permanent password as set".to_owned());
                }
                Ok(false) => {
                    last_err = Some("daemon rejected permanent password".to_owned());
                }
                Err(err) => {
                    last_err = Some(err.to_string());
                }
            }
            if attempt < PROVISION_ATTEMPTS {
                std::thread::sleep(std::time::Duration::from_secs(1));
            }
        }
        if let Some(err) = last_err {
            if !file_existed_before {
                let _ = clear_admin_password();
            }
            bail!("Failed to provision the service permanent password: {err}");
        }
        crate::platform::windows::edu_configure_service_failure_actions();
        // The service reports its password through the main IPC as soon as --server is
        // up; wait until the whole installation is observed as ready before succeeding.
        let mut ready = false;
        for attempt in 1..=PROVISION_ATTEMPTS {
            match crate::platform::windows::check_edu_service_ready() {
                Ok(()) => {
                    ready = true;
                    break;
                }
                Err(err) => {
                    if attempt == PROVISION_ATTEMPTS {
                        if !file_existed_before {
                            let _ = clear_admin_password();
                        }
                        bail!("Installation did not become ready: {err}");
                    }
                }
            }
            std::thread::sleep(std::time::Duration::from_secs(1));
        }
        if !ready {
            if !file_existed_before {
                let _ = clear_admin_password();
            }
            bail!("Installation did not become ready");
        }
        // Ensure the user config has the same password hash as the service for lock screen checks.
        if let Err(err) = crate::ipc::sync_permanent_password_storage_from_daemon() {
            hbb_common::log::warn!("Failed to sync permanent password storage: {err}");
        }
        Ok(())
    }
    #[cfg(not(windows))]
    {
        if !file_existed_before {
            validate_password_input(password)?;
        }
        set_admin_password_unchecked(password)?;
        Ok(())
    }
}

/// Number of one-second attempts to wait for the freshly started service to accept
/// the permanent password over IPC.
const PROVISION_ATTEMPTS: u32 = 30;

/// Called by the installer only after password verification. Removes the service and
/// files through the elevated uninstall script; no environment token is accepted from
/// external callers.
pub fn uninstall() -> ResultType<()> {
    #[cfg(windows)]
    fn uninstall_here() -> ResultType<()> {
        crate::platform::windows::uninstall_me(true)
    }
    #[cfg(not(windows))]
    fn uninstall_here() -> ResultType<()> {
        Ok(())
    }
    uninstall_here()
}

/// External CLI entry for --uninstall-service must never succeed on the education edition.
pub fn reject_external_uninstall_service() -> bool {
    true
}

/// Verifies the password and removes the machine only through the gated flow.
pub fn uninstall_with_password(password: &str) -> ResultType<()> {
    if !is_admin_password_set() {
        bail!("管理密码未配置，请重新安装修复");
    }
    if !verify_admin_password(password) {
        bail!("Wrong password");
    }
    uninstall()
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
        assert!(!verify_admin_password(""));
    }

    #[test]
    fn password_policy_rejects_short_inputs_and_never_trims() {
        assert!(validate_password_input("12345").is_err());
        assert!(validate_password_input("").is_err());
        assert!(validate_password_input("123456").is_ok());
        // Six spaces is valid by length, but never silently folded to a shorter value.
        assert!(validate_password_input("      ").is_ok());
        assert!(validate_password_input(" 1234").is_err());
        assert!(validate_password_input(" 12345 ").is_ok());
    }

    #[test]
    fn policy_tables_are_applied_to_both_scopes() {
        let mut overwrite = HashMap::new();
        let mut builtin = HashMap::new();
        apply_policy(&mut overwrite, &mut builtin);
        for (key, value) in FORCED_OVERWRITE_SETTINGS {
            assert_eq!(overwrite.get(key).map(String::as_str), Some(value), "{key}");
            assert!(is_protected_option(key), "{key}");
        }
        for (key, value) in FORCED_BUILTIN_OPTIONS {
            assert_eq!(builtin.get(key).map(String::as_str), Some(value), "{key}");
            assert!(is_protected_option(key), "{key}");
        }
        assert_eq!(overwrite.get(keys::OPTION_APPROVE_MODE).map(String::as_str), Some("password"));
        assert_eq!(
            overwrite.get(keys::OPTION_VERIFICATION_METHOD).map(String::as_str),
            Some("use-permanent-password")
        );
        assert_eq!(overwrite.get("allow-hide-cm").map(String::as_str), Some("Y"));
        assert_eq!(overwrite.get(keys::OPTION_ENABLE_CHECK_UPDATE).map(String::as_str), Some("N"));
        assert_eq!(overwrite.get(keys::OPTION_ALLOW_AUTO_UPDATE).map(String::as_str), Some("N"));
        assert_eq!(builtin.get(keys::OPTION_HIDE_TRAY).map(String::as_str), Some("Y"));
        assert_eq!(builtin.get(keys::OPTION_HIDE_STOP_SERVICE).map(String::as_str), Some("Y"));
    }

    #[test]
    fn protected_options_cannot_be_changed_through_any_path() {
        assert!(!allows_option_change("stop-service", "Y"));
        assert!(!allows_option_change("stop-service", ""));
        assert!(!allows_option_change(keys::OPTION_APPROVE_MODE, "click"));
        assert!(!allows_option_change(keys::OPTION_VERIFICATION_METHOD, "use-temporary-password"));
        assert!(!allows_option_change("allow-hide-cm", "N"));
        assert!(!allows_option_change(keys::OPTION_HIDE_STOP_SERVICE, "N"));
        assert!(!allows_option_change(keys::OPTION_HIDE_TRAY, "N"));
        assert!(!allows_option_change(keys::OPTION_ENABLE_CHECK_UPDATE, "Y"));
        assert!(!allows_option_change(keys::OPTION_ALLOW_AUTO_UPDATE, "Y"));
        assert!(!allows_option_change("permanent-password", ""));
        assert!(allows_option_change("enable-audio", "Y"));

        let mut batch = HashMap::from([
            ("stop-service".to_owned(), "Y".to_owned()),
            ("approve-mode".to_owned(), "click".to_owned()),
            ("enable-audio".to_owned(), "N".to_owned()),
        ]);
        let rejected = filter_protected_options(&mut batch);
        assert_eq!(rejected.len(), 2);
        assert_eq!(batch.len(), 1);
        assert_eq!(batch.get("enable-audio").map(String::as_str), Some("N"));
    }

    #[test]
    fn ui_lock_and_exit_state_defaults_locked() {
        set_ui_unlocked(false);
        assert!(!is_ui_unlocked());
        set_ui_unlocked(true);
        assert!(is_ui_unlocked());
        set_ui_unlocked(false);
        assert!(!is_ui_unlocked());
    }

    #[test]
    fn hex_round_trip_rejects_malformed_input() {
        let bytes = [0x00u8, 0x7f, 0xff];
        assert_eq!(hex_decode(&hex_encode(&bytes)), Some(bytes.to_vec()));
        assert_eq!(hex_decode("abc"), None);
        assert_eq!(hex_decode("zz"), None);
    }
}
