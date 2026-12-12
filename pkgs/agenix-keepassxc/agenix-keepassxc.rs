//! Runs agenix with the operator's age identity fetched from the unlocked
//! KeePassXC database, so the identity never rests on disk.
//!
//! git-credential-keepassxc identifies a caller by the executable of its
//! parent process. A shell script would appear as the shell, which every
//! script shares, so this is a compiled program that can be the one entry on
//! the tool's allow list. Both helper paths are fixed at build time; nothing
//! is looked up through PATH.
//!
//! The identity is written to a file that is unlinked before agenix starts.
//! agenix reads it through this process's /proc fd entry, which can be
//! reopened any number of times, so there is nothing to clean up however the
//! run ends.

use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::process::{self, Command, Stdio};

const AGENIX: &str = env!("AGENIX");
const GIT_CREDENTIAL_KEEPASSXC: &str = env!("GIT_CREDENTIAL_KEEPASSXC");
const ENTRY_URL: &str = env!("ENTRY_URL");
const KEY_PREFIX: &str = "AGE-SECRET-KEY-PQ-1";

fn fetch_identity() -> Result<String, String> {
    let mut child = Command::new(GIT_CREDENTIAL_KEEPASSXC)
        .args(["--unlock", "30", "get"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| format!("could not start git-credential-keepassxc: {e}"))?;
    child
        .stdin
        .take()
        .expect("stdin is piped")
        .write_all(format!("url={ENTRY_URL}\n\n").as_bytes())
        .map_err(|e| format!("could not send the request: {e}"))?;
    let output = child
        .wait_with_output()
        .map_err(|e| format!("git-credential-keepassxc failed: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "KeePassXC did not return the entry {ENTRY_URL} \
             (is the database unlocked, and is this program an allowed caller?)"
        ));
    }
    let key = String::from_utf8_lossy(&output.stdout)
        .lines()
        .find_map(|line| line.strip_prefix("password=").map(str::to_owned))
        .ok_or("the KeePassXC entry has no password")?;
    if !key.starts_with(KEY_PREFIX) {
        return Err("the KeePassXC entry does not hold a post-quantum age identity".into());
    }
    Ok(key)
}

fn run() -> Result<i32, String> {
    let runtime_dir = env::var("XDG_RUNTIME_DIR").map_err(|_| "XDG_RUNTIME_DIR is not set")?;
    let key = fetch_identity()?;

    let path = format!("{runtime_dir}/agenix-identity.{}", process::id());
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|e| format!("could not create the identity file: {e}"))?;
    fs::remove_file(&path).map_err(|e| format!("could not unlink the identity file: {e}"))?;
    writeln!(file, "{key}").map_err(|e| format!("could not write the identity: {e}"))?;

    let identity = format!("/proc/{}/fd/{}", process::id(), file.as_raw_fd());
    let status = Command::new(AGENIX)
        .arg("-i")
        .arg(&identity)
        .args(env::args_os().skip(1))
        .status()
        .map_err(|e| format!("could not start agenix: {e}"))?;
    Ok(status.code().unwrap_or(1))
}

fn main() {
    match run() {
        Ok(code) => process::exit(code),
        Err(message) => {
            eprintln!("agenix-keepassxc: {message}");
            process::exit(1);
        }
    }
}
