use std::process::Child;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use super::at_quit::{INSTALLER_ARGS, spawn_installer};
use super::{Failure, Install, Offer, Ready, launch_failure, open_verified};

const UNPACK_ARG: &str = "/prepare=1";
const READY_LIST: &str = r"Ardia.update\ready\ardia-ready-files.txt";
const UNPACK_DEADLINE: Duration = Duration::from_secs(5 * 60);
const UNPACK_POLL: Duration = Duration::from_millis(250);

static TRIED_BUILD: AtomicU64 = AtomicU64::new(0);

fn unpack_args() -> Vec<&'static str> {
    INSTALLER_ARGS.into_iter().chain([UNPACK_ARG]).collect()
}

fn stamp(install: &Install, offer: &Offer) -> String {
    format!("{} {}", offer.version, install.cpu.name())
}

fn unpacked(install: &Install, offer: &Offer) -> bool {
    std::fs::read_to_string(install.folder.join(READY_LIST))
        .is_ok_and(|list| list.lines().next() == Some(stamp(install, offer).as_str()))
}

fn exits_within(child: &mut Child, deadline: Duration) -> bool {
    let started = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(_)) => return true,
            Ok(None) if started.elapsed() < deadline => std::thread::sleep(UNPACK_POLL),
            Ok(None) | Err(_) => return false,
        }
    }
}

fn first_try(tried: &AtomicU64, build: u64) -> bool {
    tried.swap(build, Ordering::Relaxed) != build
}

fn unpack(install: &Install, ready: &Ready) -> Result<bool, Failure> {
    if unpacked(install, &ready.offer) {
        return Ok(true);
    }
    if !first_try(&TRIED_BUILD, ready.offer.build) {
        return Ok(false);
    }
    let (folder, file, run_path) = open_verified(ready)?;
    let mut child = spawn_installer(&run_path, &unpack_args(), true, &AtomicBool::new(false))
        .map_err(|error| launch_failure(&error))?;
    if !exits_within(&mut child, UNPACK_DEADLINE) {
        log::warn!("[updater] the installer is still unpacking the update, so Ardia stops waiting");
    }
    drop((folder, file));
    Ok(unpacked(install, &ready.offer))
}

pub fn unpack_or_note(install: &Install, ready: &Ready) {
    let build = ready.offer.build;
    match unpack(install, ready) {
        Ok(true) => log::info!("[updater] build {build} is unpacked and waits for Ardia to quit"),
        Ok(false) => {
            log::info!(
                "[updater] build {build} wasn't unpacked ahead; it unpacks after Ardia quits"
            )
        }
        Err(failure) => log::warn!(
            "[updater] build {build} wasn't unpacked ahead: {}",
            failure.describe()
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::windows_updates::this_cpu;
    use std::path::Path;

    fn install_in(folder: &Path) -> Install {
        Install {
            folder: folder.to_path_buf(),
            version: "0.2.51".to_owned(),
            build: 7300,
            cpu: this_cpu(),
        }
    }

    fn offer(version: &str) -> Offer {
        Offer {
            version: version.to_owned(),
            build: 7400,
            url: String::new(),
            sha256: [0; 32],
            bytes: 1,
        }
    }

    #[test]
    fn an_installer_that_cant_unpack_ahead_waits_for_ardia_instead_of_closing_it() {
        let args = unpack_args();
        assert!(args.starts_with(&INSTALLER_ARGS));
        assert!(args.contains(&"/relaunch=1"));
        assert!(args.contains(&UNPACK_ARG));
    }

    #[test]
    fn only_the_offered_version_for_this_cpu_counts_as_unpacked() {
        let folder = tempfile::tempdir().unwrap();
        let install = install_in(folder.path());
        assert!(!unpacked(&install, &offer("0.2.52")));
        let list = folder.path().join(READY_LIST);
        std::fs::create_dir_all(list.parent().unwrap()).unwrap();
        let cpu = this_cpu().name();
        std::fs::write(&list, format!("0.2.52 {cpu}\r\n10|chrome.dll\r\n")).unwrap();
        assert!(unpacked(&install, &offer("0.2.52")));
        assert!(!unpacked(&install, &offer("0.2.53")));
        assert!(!unpacked(&install, &offer("0.2.5")));
        std::fs::write(&list, "0.2.52 other\r\n10|chrome.dll\r\n").unwrap();
        assert!(!unpacked(&install, &offer("0.2.52")));
        std::fs::write(&list, "").unwrap();
        assert!(!unpacked(&install, &offer("0.2.52")));
    }

    #[test]
    fn a_build_that_didnt_unpack_is_tried_once_until_another_is_offered() {
        let tried = AtomicU64::new(0);
        assert!(first_try(&tried, 7400));
        assert!(!first_try(&tried, 7400));
        assert!(first_try(&tried, 7500));
    }
}
