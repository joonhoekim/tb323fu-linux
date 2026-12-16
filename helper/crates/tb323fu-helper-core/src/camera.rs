// SPDX-License-Identifier: GPL-3.0-or-later
//! Which libcamera PipeWire uses for the cameras: the distribution's, or the one
//! with the patches of userspace/libcamera (NixOS module, package tb323fu-libcamera).

use crate::sys;
use std::fs;

/// The package's PipeWire plugin.
pub const PLUGIN: &str = "/usr/lib/tb323fu-libcamera/spa-0.2/libcamera/libspa-libcamera.so";
const NIXOS_UNITS: [&str; 2] = [
    "/etc/systemd/user/wireplumber.service.d/overrides.conf",
    "/etc/systemd/user/wireplumber.service",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    /// The session's WirePlumber runs with the patched libcamera.
    Patched,
    /// Installed, but no WirePlumber runs with it (log in again).
    Installed,
    /// The distribution's libcamera.
    Distribution,
}

impl State {
    pub fn name(self) -> &'static str {
        match self {
            State::Patched => "patched",
            State::Installed => "installed",
            State::Distribution => "distribution",
        }
    }
}

/// An environment (or a unit file) that selects the patched libcamera: the
/// package through SPA_PLUGIN_DIR, the NixOS module through the tuning folder.
fn selects_patched(env: &str) -> bool {
    env.split(['\0', '\n', '"']).any(|v| {
        (v.contains("SPA_PLUGIN_DIR=") && v.contains("/tb323fu-libcamera/"))
            || (v.contains("LIBCAMERA_IPA_CONFIG_PATH=") && v.contains("ipa-patched"))
    })
}

fn installed() -> bool {
    sys::path(PLUGIN).exists()
        || NIXOS_UNITS.iter().any(|u| fs::read_to_string(sys::path(u)).is_ok_and(|t| selects_patched(&t)))
}

fn running() -> bool {
    let Ok(dir) = fs::read_dir(sys::path("/proc")) else { return false };
    dir.flatten().any(|e| {
        e.file_name().to_string_lossy().bytes().all(|c| c.is_ascii_digit())
            && fs::read_to_string(e.path().join("comm")).is_ok_and(|c| c.trim() == "wireplumber")
            && fs::read(e.path().join("environ")).is_ok_and(|v| selects_patched(&String::from_utf8_lossy(&v)))
    })
}

pub fn state() -> State {
    if !installed() {
        State::Distribution
    } else if running() {
        State::Patched
    } else {
        State::Installed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn environments() {
        assert!(selects_patched("A=1\0SPA_PLUGIN_DIR=/usr/lib/tb323fu-libcamera/spa-0.2:/usr/lib/spa-0.2\0"));
        assert!(selects_patched("[Service]\nEnvironment=\"LIBCAMERA_IPA_CONFIG_PATH=/nix/store/x/ipa-patched\"\n"));
        assert!(!selects_patched("LIBCAMERA_IPA_CONFIG_PATH=/usr/share/libcamera/ipa\0SPA_PLUGIN_DIR=/usr/lib/spa-0.2\0"));
    }

    #[test]
    fn states() {
        let _l = sys::TEST_ENV.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!("tb323fu-camera-{}", std::process::id()));
        let put = |p: &str, t: &str| {
            let f = root.join(p.trim_start_matches('/'));
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, t).unwrap();
        };
        put("/proc/7/comm", "wireplumber\n");
        put("/proc/7/environ", "HOME=/home/u\0");
        std::env::set_var("TB323FU_SYSFS_ROOT", &root);
        let a = state();
        put(PLUGIN, "");
        let b = state();
        put("/proc/7/environ", "SPA_PLUGIN_DIR=/usr/lib/tb323fu-libcamera/spa-0.2:/usr/lib/spa-0.2\0");
        let c = state();
        std::env::remove_var("TB323FU_SYSFS_ROOT");
        let _ = fs::remove_dir_all(&root);
        assert_eq!((a, b, c), (State::Distribution, State::Installed, State::Patched));
    }
}
