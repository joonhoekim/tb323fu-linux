// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Joonhoe Kim
//! tb323fu-helperd: system D-Bus service (`io.github.joonhoekim.OpenDeviceHelper1`)
//! for the device-specific features of the Lenovo TB323FU. See docs/helper.md.
//!
//!   tb323fu-helperd [--session] [--no-polkit]
//!     --session    own the name on the session bus (tests)
//!     --no-polkit  skip authorization (tests on a private bus only)
//! Environment: TB323FU_SYSFS_ROOT (fake device tree), TB323FU_CONFIG (config file).

mod diag;
mod ifaces;
mod kernel;
mod mesa;
mod led;
mod nm;
mod polkit;
mod selfupdate;

use ifaces::*;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tb323fu_helper_core::config::{config_path, Config};
use tb323fu_helper_core::features as f;
use tb323fu_helper_core::memory as mem;
use tb323fu_helper_core::perf;
use zbus::object_server::SignalEmitter;

pub const BUS: &str = "io.github.joonhoekim.OpenDeviceHelper1";

/// State that lives only while the daemon runs.
#[derive(Default)]
pub struct Runtime {
    /// thermal profile last written
    thermal_applied: Option<String>,
    /// the panel heat limit holds the backlight
    panel_limited: bool,
    /// CPU limits last written: (profile, limits, boost)
    cpu_applied: Option<(String, [u32; 4], Option<bool>)>,
    /// Wi-Fi: power saving wanted off
    wifi_want_off: bool,
    wifi_ticks: u32,
    /// motors the gain was written to (a reloaded driver gets it again)
    haptics_seen: Vec<std::path::PathBuf>,
    full_by: Option<FullBy>,
    /// stall rescue: since when charging has stood still below the start threshold
    stall_since: Option<Instant>,
    stall_rescued: Option<Instant>,
    /// "current" Bypass: since when the charger has not been charging
    bypass_idle_since: Option<Instant>,
    bypass_armed: Option<Instant>,
    /// a charging restart in progress (charge_tick)
    arm: Option<Arm>,
    /// a failed charge threshold restore waiting to be retried (charge_tick)
    restore_retry: Option<RestoreRetry>,
}

impl Runtime {
    /// Retry a failed threshold restore next poll (5 s), then at most once a minute.
    fn schedule_restore_retry(&mut self, resume: Option<ArmFor>, now: Instant, error: String) {
        let delay = if self.restore_retry.is_some() { 60 } else { 5 };
        eprintln!("tb323fu-helperd: restoring charge limit: {error}; retry in {delay} s");
        self.restore_retry = Some(RestoreRetry { at: now + Duration::from_secs(delay), resume });
    }
}

/// A failed charge threshold restore waiting to be retried in charge_tick.
#[derive(Debug, Clone, Copy, PartialEq)]
struct RestoreRetry {
    /// Earliest time for the next write attempt.
    at: Instant,
    /// When the restore came from a charging restart, resume Wait on success.
    resume: Option<ArmFor>,
}

/// Keep the target (local week minute) until the window ends, even if a
/// manual charge limit has taken over. Otherwise the next poll starts it again.
#[derive(Clone, Copy)]
enum FullBy {
    Active(i32),
    Overridden(i32),
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum ArmFor {
    Bypass,
    Stall,
}

/// The firmware starts charging again only with a full charge current limit
/// and after its limit has crossed the charge: Raise (limit up, full current),
/// Low (limit below the charge), Wait (limit back), one step per tick.
#[derive(Debug, Clone, Copy, PartialEq)]
struct Arm {
    what: ArmFor,
    stage: ArmStage,
    at: Instant,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum ArmStage {
    Raise,
    Low,
    Wait,
}

#[cfg_attr(test, derive(Default))]
pub struct Shared {
    /// Serialize charging decisions, sysfs writes and their state updates.
    /// Take before cfg or rt, and release before awaiting D-Bus calls.
    charge_lock: Mutex<()>,
    cfg: Mutex<Config>,
    cfg_path: std::path::PathBuf,
    pub no_polkit: bool,
    pub features: Vec<String>,
    pub firmware: Mutex<Option<std::collections::BTreeMap<String, String>>>,
    pub led: led::Led,
    last_gpu: Mutex<Option<(String, [u32; 2])>>,
    ppd_profile: Mutex<Option<String>>,
    pub rt: Mutex<Runtime>,
}

/// The thermal profile that goes with a performance profile.
pub fn thermal_for(perf_profile: &str) -> &'static str {
    match perf_profile {
        "power-saver" => "quiet",
        "performance" => "performance",
        _ => "default",
    }
}

impl Shared {
    pub fn cfg(&self) -> Config {
        self.cfg.lock().unwrap().clone()
    }

    /// Change the configuration and persist it.
    pub fn update(&self, change: impl FnOnce(&mut Config)) {
        let mut g = self.cfg.lock().unwrap();
        change(&mut g);
        if let Err(e) = g.save(&self.cfg_path) {
            eprintln!("tb323fu-helperd: saving {}: {e}", self.cfg_path.display());
        }
    }

    pub fn reload(&self) {
        let _charge = self.charge_lock.lock().unwrap();
        let (c, _) = Config::load(&self.cfg_path);
        *self.cfg.lock().unwrap() = c;
        self.rt.lock().unwrap().haptics_seen.clear();
        apply_startup(self);
        self.haptics_tick();
    }

    /// The profile whose GPU limits are in effect.
    pub fn gpu_profile(&self) -> String {
        let c = self.cfg();
        if c.gpu.follow_power_profiles {
            if let Some(p) = self.ppd_profile.lock().unwrap().clone() {
                return p;
            }
        }
        c.gpu.profile
    }

    /// Apply the GPU floor/cap of the current profile when it changed.
    pub async fn gpu_tick(&self, conn: &zbus::Connection, force: bool) {
        let ppd = if self.cfg().gpu.follow_power_profiles { ppd_active_profile(conn).await } else { None };
        *self.ppd_profile.lock().unwrap() = ppd;
        let profile = self.gpu_profile();
        if let (true, Some(lim)) = (f::gpu_dir().exists(), self.cfg().gpu.floors.get(&profile).copied()) {
            let mut last = self.last_gpu.lock().unwrap();
            if force || last.as_ref() != Some(&(profile.clone(), lim)) {
                match f::gpu_apply(lim[0], lim[1]) {
                    Ok(()) => eprintln!("tb323fu-helperd: GPU profile {profile}: {}..{} MHz", lim[0], lim[1]),
                    Err(e) => eprintln!("tb323fu-helperd: GPU: {e}"),
                }
                *last = Some((profile, lim));
            }
        }
        self.cpu_tick(force);
    }

    /// The CPU limits of a performance profile (the whole range without an entry).
    pub fn cpu_limits_of(&self, profile: &str) -> Option<[u32; 4]> {
        self.cfg().cpu.limits.get(profile).copied().or_else(perf::cpu_full_range)
    }

    /// Apply the CPU limits of the current profile when they (or boost, which
    /// resets the maximum) changed.
    pub fn cpu_tick(&self, force: bool) {
        if !perf::cpu_limits_available() {
            return;
        }
        let profile = self.gpu_profile();
        let Some(lim) = self.cpu_limits_of(&profile) else { return };
        let key = (profile.clone(), lim, f::cpu_boost());
        let mut rt = self.rt.lock().unwrap();
        if force || rt.cpu_applied.as_ref() != Some(&key) {
            match perf::cpu_apply(lim) {
                Ok(()) => eprintln!("tb323fu-helperd: CPU profile {profile}: little {}..{}, big {}..{} MHz", lim[0], lim[1], lim[2], lim[3]),
                Err(e) => eprintln!("tb323fu-helperd: CPU: {e}"),
            }
            rt.cpu_applied = Some(key);
        }
    }

    /// The thermal profile that should be in effect.
    pub fn thermal_target(&self) -> String {
        let c = self.cfg();
        if c.thermal.follow_performance { thermal_for(&self.gpu_profile()).to_string() } else { c.thermal.profile }
    }

    /// Write the thermal profile when it changed; end `performance` when a
    /// battery or the board gets too hot (persisted as `default`, signalled).
    pub async fn thermal_tick(&self, conn: &zbus::Connection, force: bool) {
        if !perf::thermal_profile_available() {
            return;
        }
        let mut want = self.thermal_target();
        if want == "performance" {
            if let Some(reason) = perf::performance_guard_now() {
                eprintln!("tb323fu-helperd: thermal profile performance ended: {reason}");
                self.update(|c| {
                    c.thermal.profile = "default".into();
                    c.thermal.follow_performance = false;
                });
                want = "default".into();
                if let Ok(em) = SignalEmitter::new(conn, P_THERMAL) {
                    let _ = Thermal::profile_fallback(&em, &reason).await;
                    invalidate(&em, Thermal::IFACE, Thermal::PROPS).await;
                }
            }
        }
        let changed = force || self.rt.lock().unwrap().thermal_applied.as_deref() != Some(want.as_str());
        if changed {
            match perf::apply_thermal_profile(&want) {
                Ok(()) => eprintln!("tb323fu-helperd: thermal profile {want}"),
                Err(e) => eprintln!("tb323fu-helperd: thermal profile {want}: {e}"),
            }
            self.rt.lock().unwrap().thermal_applied = Some(want.clone());
        }
        self.performance_bypass_tick(want == "performance");
    }

    /// Bypass while the thermal profile is performance on external power
    /// (when `performance_bypass`), undone when performance ends.
    fn performance_bypass_tick(&self, perf_on: bool) {
        let _charge = self.charge_lock.lock().unwrap();
        let c = self.cfg();
        if perf_on {
            if c.thermal.performance_bypass && !c.battery.bypass && !c.thermal.bypass_declined && f::battery_dir().is_some() && f::external_power() {
                match self.set_bypass_locked(true) {
                    Ok(()) => {
                        self.update(|c| c.thermal.bypass_auto = true);
                        eprintln!("tb323fu-helperd: Bypass on for the performance thermal profile");
                    }
                    Err(e) => eprintln!("tb323fu-helperd: Bypass: {e}"),
                }
            }
            return;
        }
        if c.thermal.bypass_declined {
            self.update(|c| c.thermal.bypass_declined = false);
        }
        if c.thermal.bypass_auto {
            if c.battery.bypass {
                if let Err(e) = self.set_bypass_locked(false) {
                    eprintln!("tb323fu-helperd: Bypass: {e}");
                }
            }
            self.update(|c| c.thermal.bypass_auto = false);
        }
    }

    pub fn set_bypass(&self, on: bool) -> Result<(), String> {
        let _charge = self.charge_lock.lock().unwrap();
        self.set_bypass_locked(on)?;
        self.update(|c| {
            c.thermal.bypass_auto = false;
            c.thermal.bypass_declined = !on;
        });
        Ok(())
    }

    /// Bypass: hold the battery where it is (limit = current capacity);
    /// off restores the previous limit.
    fn set_bypass_locked(&self, on: bool) -> Result<(), String> {
        let cfg = self.cfg();
        if on && !cfg.battery.bypass {
            let info = f::battery_info()?;
            let current = f::bypass_uses_current(&cfg.battery.bypass_method);
            let saved_ua = if current {
                let (now, max) = f::charge_current().ok_or("no charge current limit in this kernel")?;
                f::set_charge_current(max)?;
                f::set_charge_limit(100, cfg.battery.recharge_gap)?;
                self.arm(ArmFor::Bypass, Instant::now());
                Some(now)
            } else {
                f::set_charge_limit(info.capacity.max(f::CHARGE_LIMIT_MIN).min(100), cfg.battery.recharge_gap)?;
                let mut rt = self.rt.lock().unwrap();
                rt.arm = None;
                rt.restore_retry = None;
                None
            };
            let prev = cfg.battery.charge_limit;
            self.update(|c| {
                c.battery.saved_limit = Some(prev);
                c.battery.saved_current_ua = saved_ua;
                c.battery.bypass = true;
            });
        } else if !on && cfg.battery.bypass {
            self.restore_charge_current();
            let back = cfg.battery.saved_limit.unwrap_or(cfg.battery.charge_limit);
            f::set_charge_limit(back, cfg.battery.recharge_gap)?;
            {
                let mut rt = self.rt.lock().unwrap();
                rt.arm = None;
                rt.restore_retry = None;
            }
            self.update(|c| {
                c.battery.charge_limit = back;
                c.battery.bypass = false;
                c.battery.saved_limit = None;
            });
        }
        Ok(())
    }

    /// Give the charge current limit back after the "current" Bypass (a
    /// saved 0, or none, restores the maximum).
    fn restore_charge_current(&self) {
        let Some(saved) = self.cfg().battery.saved_current_ua else { return };
        if let Some((_, max)) = f::charge_current() {
            let ua = if saved == 0 { max } else { saved };
            if let Err(e) = f::set_charge_current(ua) {
                eprintln!("tb323fu-helperd: Bypass: {e}");
                return;
            }
        }
        self.update(|c| c.battery.saved_current_ua = None);
    }

    fn arm(&self, what: ArmFor, now: Instant) {
        let mut rt = self.rt.lock().unwrap();
        rt.arm = Some(Arm { what, stage: ArmStage::Raise, at: now });
        rt.restore_retry = None;
    }

    /// Charging the firmware should be doing but is not (one step per tick):
    /// - "current" Bypass: once the charger charges, the charge current goes
    ///   down to `bypass_current_ma` (the firmware does not start charging
    ///   under a small limit); 20 s not charging on external power (a
    ///   replugged charger) starts it again, at most every 2 minutes;
    /// - stall rescue: 3 minutes on external power, below the start threshold
    ///   and "Not charging" (the firmware stopped by itself), at most every
    ///   30 minutes.
    pub fn charge_tick(&self, now: Instant) {
        let _charge = self.charge_lock.lock().unwrap();
        let c = self.cfg();
        let Ok(i) = f::battery_info() else { return };
        let current_bypass = c.battery.bypass && c.battery.saved_current_ua.is_some();
        let charging = i.status == "Charging";
        let target_ua = c.battery.bypass_current_ma * 1000;
        let stalled = c.battery.stall_rescue && !c.battery.bypass && i.online
            && i.status == "Not charging" && f::charge_start().is_some_and(|s| i.capacity < s);
        let mut rt = self.rt.lock().unwrap();
        if let Some(r) = rt.restore_retry {
            let cancelled = match r.resume {
                Some(ArmFor::Bypass) => !current_bypass,
                Some(ArmFor::Stall) => c.battery.bypass,
                None => c.battery.bypass || matches!(rt.full_by, Some(FullBy::Active(_))),
            };
            if cancelled {
                rt.restore_retry = None;
                return;
            }
            if now < r.at {
                return;
            }
            let back = if current_bypass || matches!(rt.full_by, Some(FullBy::Active(_))) {
                100
            } else {
                c.battery.charge_limit
            };
            drop(rt);
            match f::set_charge_limit(back, c.battery.recharge_gap) {
                Ok(()) => {
                    let mut rt = self.rt.lock().unwrap();
                    if rt.restore_retry == Some(r) {
                        rt.restore_retry = None;
                        if let Some(what) = r.resume {
                            rt.arm = Some(Arm { what, stage: ArmStage::Wait, at: now });
                        }
                    }
                }
                Err(e) => {
                    let mut rt = self.rt.lock().unwrap();
                    if rt.restore_retry == Some(r) {
                        rt.schedule_restore_retry(r.resume, now, e);
                    }
                }
            }
            return;
        }
        if let Some(a) = rt.arm {
            let cancelled = match a.what {
                ArmFor::Bypass => !current_bypass,
                // Bypass owns the thresholds; once lowered for a stall, the
                // limit must still go back even if rescue is switched off.
                ArmFor::Stall => c.battery.bypass,
            };
            if cancelled {
                rt.arm = None;
                return;
            }
            let back = match a.what {
                ArmFor::Bypass => 100,
                ArmFor::Stall if matches!(rt.full_by, Some(FullBy::Active(_))) => 100,
                ArmFor::Stall => c.battery.charge_limit,
            };
            if charging && a.stage != ArmStage::Low {
                rt.arm = None;
                drop(rt);
                if a.what == ArmFor::Bypass {
                    if let Err(e) = f::set_charge_current(target_ua) {
                        eprintln!("tb323fu-helperd: Bypass: {e}");
                    }
                } else {
                    eprintln!("tb323fu-helperd: stalled charging restarted through the limit at {} %", i.capacity);
                }
                return;
            }
            let wait = now.saturating_duration_since(a.at);
            match a.stage {
                ArmStage::Raise if wait >= Duration::from_secs(6) => {
                    if i.capacity <= 55 {
                        eprintln!("tb323fu-helperd: charging does not start at {} %: too low to restart through the limit", i.capacity);
                        rt.arm = None;
                        drop(rt);
                        if a.what == ArmFor::Bypass {
                            let _ = f::set_charge_current(target_ua);
                        }
                    } else {
                        drop(rt);
                        let _ = f::set_charge_limit(55, c.battery.recharge_gap.min(5));
                        let mut rt = self.rt.lock().unwrap();
                        if rt.arm == Some(a) {
                            rt.arm = Some(Arm { stage: ArmStage::Low, at: now, ..a });
                        }
                    }
                }
                ArmStage::Low if wait >= Duration::from_secs(4) => {
                    drop(rt);
                    match f::set_charge_limit(back, c.battery.recharge_gap) {
                        Ok(()) => {
                            let mut rt = self.rt.lock().unwrap();
                            if rt.arm == Some(a) {
                                rt.arm = Some(Arm { stage: ArmStage::Wait, at: now, ..a });
                            }
                        }
                        Err(e) => {
                            let mut rt = self.rt.lock().unwrap();
                            if rt.arm == Some(a) {
                                rt.arm = None;
                                rt.schedule_restore_retry(Some(a.what), now, e);
                            }
                        }
                    }
                }
                ArmStage::Wait if wait >= Duration::from_secs(30) => {
                    eprintln!("tb323fu-helperd: charging did not start again at {} %", i.capacity);
                    rt.arm = None;
                    drop(rt);
                    if a.what == ArmFor::Bypass {
                        let _ = f::set_charge_current(target_ua);
                    }
                }
                _ => {}
            }
            return;
        }
        if current_bypass {
            rt.stall_since = None;
            if charging || !i.online {
                rt.bypass_idle_since = None;
                drop(rt);
                if charging && f::charge_current().is_some_and(|(ua, _)| ua != target_ua) {
                    let _ = f::set_charge_current(target_ua);
                }
                return;
            }
            let since = *rt.bypass_idle_since.get_or_insert(now);
            if now.saturating_duration_since(since) >= Duration::from_secs(20)
                && rt.bypass_armed.is_none_or(|t| now.saturating_duration_since(t) >= Duration::from_secs(120))
            {
                rt.bypass_armed = Some(now);
                rt.bypass_idle_since = None;
                drop(rt);
                if let Some((_, max)) = f::charge_current() {
                    let _ = f::set_charge_current(max);
                }
                eprintln!("tb323fu-helperd: Bypass: the charger stopped at {} %, starting it again", i.capacity);
                self.arm(ArmFor::Bypass, now);
            }
            return;
        }
        rt.bypass_idle_since = None;
        if !stalled {
            rt.stall_since = None;
            return;
        }
        let since = *rt.stall_since.get_or_insert(now);
        if now.saturating_duration_since(since) >= Duration::from_secs(180)
            && rt.stall_rescued.is_none_or(|t| now.saturating_duration_since(t) >= Duration::from_secs(1800))
        {
            rt.stall_rescued = Some(now);
            rt.stall_since = None;
            if i.capacity <= 55 {
                eprintln!("tb323fu-helperd: charging does not start at {} %: too low to restart through the limit", i.capacity);
            } else {
                // the limit is already up: cross the charge right away
                rt.arm = Some(Arm { what: ArmFor::Stall, stage: ArmStage::Low, at: now });
                drop(rt);
                let _ = f::set_charge_limit(55, c.battery.recharge_gap.min(5));
            }
        }
    }

    /// Hold the backlight at 178/255 while the panel is hot; give back the
    /// brightness afterwards unless someone changed it meanwhile.
    pub fn panel_tick(&self) {
        if !perf::panel_limit_available() {
            return;
        }
        let c = self.cfg().thermal;
        let mut rt = self.rt.lock().unwrap();
        let on = c.panel_limit;
        let limit = on && perf::panel_temp_mc().is_some_and(|t| perf::panel_should_limit(t, rt.panel_limited));
        let Some((b, max)) = perf::backlight() else { return };
        let cap = perf::panel_cap(max);
        if limit {
            if b > cap {
                if !rt.panel_limited {
                    eprintln!("tb323fu-helperd: panel hot: backlight held at {cap}/{max}");
                }
                self.update(|c| c.thermal.panel_saved = Some(b));
                if let Err(e) = perf::set_backlight(cap) {
                    eprintln!("tb323fu-helperd: {e}");
                }
            }
            rt.panel_limited = true;
        } else if rt.panel_limited || c.panel_saved.is_some() {
            rt.panel_limited = false;
            if let Some(s) = c.panel_saved {
                self.update(|c| c.thermal.panel_saved = None);
                if b == cap {
                    let _ = perf::set_backlight(s);
                }
            }
        }
    }

    pub fn panel_limited(&self) -> bool {
        self.rt.lock().unwrap().panel_limited
    }

    /// Wi-Fi power saving off while the performance profile is in effect
    /// (`wifi.low_latency_performance`); back on afterwards. Interfaces whose
    /// connection profile sets power saving belong to NetworkManager and are
    /// left alone. Re-checked once a minute (a reconnect can reset it).
    pub async fn wifi_tick(&self, conn: &zbus::Connection, force: bool) {
        let want_off = self.cfg().wifi.low_latency_performance && self.gpu_profile() == "performance";
        let (run, restore) = {
            let mut rt = self.rt.lock().unwrap();
            rt.wifi_ticks = rt.wifi_ticks.wrapping_add(1);
            let changed = rt.wifi_want_off != want_off;
            rt.wifi_want_off = want_off;
            let run = want_off && (force || changed || rt.wifi_ticks % 12 == 0);
            (run, if want_off { Vec::new() } else { self.cfg().wifi.power_save_off })
        };
        if !restore.is_empty() {
            self.update(|c| c.wifi.power_save_off.clear());
        }
        for i in restore {
            match perf::set_wifi_power_save(&i, true) {
                Ok(()) => eprintln!("tb323fu-helperd: Wi-Fi {i}: power saving back on"),
                Err(e) => eprintln!("tb323fu-helperd: Wi-Fi {i}: {e}"),
            }
        }
        if !run || perf::iw().is_none() {
            return;
        }
        for i in perf::wifi_interfaces() {
            if nm::owns_power_save(conn, &i).await || perf::wifi_power_save(&i) != Some(true) {
                continue;
            }
            match perf::set_wifi_power_save(&i, false) {
                Ok(()) => {
                    eprintln!("tb323fu-helperd: Wi-Fi {i}: power saving off (performance)");
                    self.update(|c| {
                        if !c.wifi.power_save_off.contains(&i) {
                            c.wifi.power_save_off.push(i);
                        }
                    });
                }
                Err(e) => eprintln!("tb323fu-helperd: Wi-Fi {i}: {e}"),
            }
        }
    }

    pub fn wifi_available(&self) -> bool {
        perf::iw().is_some() && !perf::wifi_interfaces().is_empty()
    }

    /// "Full by": raise the limit to 100 % when the estimated charging time
    /// before the target begins; back to the configured limit two hours after
    /// the target, or at once when unplugged after it. Not while Bypass is on.
    pub fn full_by_tick(&self, now: Instant) {
        let _charge = self.charge_lock.lock().unwrap();
        self.full_by_tick_locked(now);
    }

    fn full_by_tick_locked(&self, now: Instant) {
        use tb323fu_helper_core::schedule as sch;
        let c = self.cfg();
        let Ok(target_min) = sch::parse_hhmm(&c.battery.full_by) else {
            self.full_by_end_locked(false, now);
            return;
        };
        if f::battery_dir().is_none() {
            return;
        }
        let Some(min) = sch::now_week_minute() else { return };
        let window = self.rt.lock().unwrap().full_by;
        match window {
            // Bypass takes over the thresholds, not a manual override's expiry.
            Some(FullBy::Active(_)) if c.battery.bypass => self.full_by_end_locked(false, now),
            Some(FullBy::Active(t) | FullBy::Overridden(t)) => {
                let d = sch::delta_to(min, t);
                if d <= -sch::HOLD_AFTER_MIN || (d <= 0 && !f::external_power()) {
                    self.full_by_end_locked(true, now);
                }
            }
            None if c.battery.bypass => {}
            None => {
                let Some(until) = sch::until_target(min, target_min, &c.battery.full_by_days) else { return };
                let Ok(i) = f::battery_info() else { return };
                let input = f::charger_info();
                let need = sch::charge_minutes(i.capacity, i.charge_counter_mah, input.input_mv * input.input_ma / 1000);
                if until > 0 && until <= need && i.charge_limit < 100 {
                    match f::set_charge_limit(100, c.battery.recharge_gap) {
                        Ok(()) => {
                            eprintln!("tb323fu-helperd: full by {}: charging to 100 % ({until} min left, ~{need} min needed)", c.battery.full_by);
                            let mut rt = self.rt.lock().unwrap();
                            rt.full_by = Some(FullBy::Active((min + until).rem_euclid(sch::WEEK)));
                            rt.restore_retry = None;
                        }
                        Err(e) => eprintln!("tb323fu-helperd: full by: {e}"),
                    }
                }
            }
        }
    }

    pub fn set_manual_limit(&self, percent: u32) -> Result<(), String> {
        let _charge = self.charge_lock.lock().unwrap();
        f::set_charge_limit(percent, self.cfg().battery.recharge_gap)?;
        let mut rt = self.rt.lock().unwrap();
        rt.restore_retry = None;
        rt.arm = None;
        rt.stall_since = None;
        if let Some(FullBy::Active(t)) = rt.full_by {
            rt.full_by = Some(FullBy::Overridden(t));
        }
        drop(rt);
        self.restore_charge_current();
        self.update(|c| {
            c.battery.charge_limit = percent;
            c.battery.bypass = false;
            c.battery.saved_limit = None;
            c.thermal.bypass_auto = false;
            c.thermal.bypass_declined = true;
        });
        Ok(())
    }

    /// End a "full by" window (with `restore`, write the configured limit back).
    fn full_by_end_locked(&self, restore: bool, now: Instant) {
        let c = self.cfg();
        let was_active = matches!(self.rt.lock().unwrap().full_by.take(), Some(FullBy::Active(_)));
        if !was_active || !restore || c.battery.bypass {
            return;
        }
        match f::set_charge_limit(c.battery.charge_limit, c.battery.recharge_gap) {
            Ok(()) => {
                self.rt.lock().unwrap().restore_retry = None;
                eprintln!("tb323fu-helperd: full by: limit back to {} %", c.battery.charge_limit);
            }
            Err(e) => self.rt.lock().unwrap().schedule_restore_retry(None, now, e),
        }
    }

    pub fn full_by_active(&self) -> bool {
        matches!(self.rt.lock().unwrap().full_by, Some(FullBy::Active(_)))
    }

    /// Write the vibration strength to motors that appeared (start, driver reload).
    pub fn haptics_tick(&self) {
        let nodes: Vec<std::path::PathBuf> = tb323fu_helper_core::haptics::motors().into_iter().map(|m| m.node).collect();
        let mut rt = self.rt.lock().unwrap();
        if nodes.is_empty() || rt.haptics_seen == nodes {
            return;
        }
        let s = self.cfg().haptics.strength;
        match tb323fu_helper_core::haptics::set_strength(s) {
            Ok(()) => eprintln!("tb323fu-helperd: vibration strength {s} %"),
            Err(e) => eprintln!("tb323fu-helperd: vibration: {e}"),
        }
        rt.haptics_seen = nodes;
    }

    /// Everything that follows the performance profile.
    pub async fn profile_tick(&self, conn: &zbus::Connection, force: bool) {
        self.gpu_tick(conn, force).await;
        self.thermal_tick(conn, force).await;
        self.wifi_tick(conn, force).await;
    }

    /// Redraw the LED ring now (its thread redraws by itself otherwise).
    pub fn ledring_tick(&self, force: bool) {
        if force {
            self.led.kick();
        }
    }
}

/// power-profiles-daemon's ActiveProfile, if it runs.
async fn ppd_active_profile(conn: &zbus::Connection) -> Option<String> {
    for (dest, path, iface) in [
        ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles", "org.freedesktop.UPower.PowerProfiles"),
        ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles", "net.hadess.PowerProfiles"),
    ] {
        let reply = conn
            .call_method(Some(dest), path, Some("org.freedesktop.DBus.Properties"), "Get", &(iface, "ActiveProfile"))
            .await;
        if let Ok(m) = reply {
            if let Ok(v) = m.body().deserialize::<zbus::zvariant::OwnedValue>() {
                if let Ok(s) = String::try_from(v) {
                    return Some(s);
                }
            }
        }
    }
    None
}

/// Settings applied once at start (and on Reload).
fn apply_startup(s: &Shared) {
    let c = s.cfg();
    if f::battery_dir().is_some() {
        let current = c.battery.bypass && c.battery.saved_current_ua.is_some();
        let limit = if current {
            Ok(100)
        } else if c.battery.bypass {
            f::battery_info().map(|i| i.capacity.clamp(f::CHARGE_LIMIT_MIN, 100))
        } else {
            Ok(c.battery.charge_limit)
        };
        if let Err(e) = limit.and_then(|l| f::set_charge_limit(l, c.battery.recharge_gap)) {
            eprintln!("tb323fu-helperd: charge limit: {e}");
        }
        if current {
            if let Some((_, max)) = f::charge_current() {
                let _ = f::set_charge_current(max);
            }
            s.arm(ArmFor::Bypass, Instant::now());
        } else {
            s.restore_charge_current();
        }
    }
    if f::refresh_available() {
        if let Some(p) = c.refresh.policy.as_deref().and_then(|p| f::policy_value(p).ok()) {
            let _ = f::refresh_set("policy", p);
        }
        for (k, v) in [("hz", c.refresh.hz), ("ms60", c.refresh.ms60), ("ms30", c.refresh.ms30)] {
            if let Some(v) = v {
                let _ = f::refresh_set(k, v);
            }
        }
    }
    if f::cpu_boost().is_some() {
        if let Err(e) = f::set_cpu_boost(c.cpu.boost) {
            eprintln!("tb323fu-helperd: {e}");
        }
    }
    if f::usb_wake().is_some() {
        let _ = f::set_usb_wake(c.usb.wake);
    }
    if let (Some(on), Some(_)) = (c.usb.charger_wake, f::charger_wake()) {
        let _ = f::set_charger_wake(on);
    }
    if f::tap_wake().is_some() {
        let _ = f::set_tap_wake(c.touch.tap_to_wake);
    }
    if let Some(on) = c.usb.dev_mode {
        if f::gadget().is_some() {
            let _ = f::set_dev_mode(on);
        }
    }
    let m = c.memory;
    if (m.zram.is_some() || m.zram_size_mib.is_some()) && !mem::declarative() && mem::unit_installed() {
        std::thread::spawn(move || {
            if let Err(e) = zram_apply(&m, false) {
                eprintln!("tb323fu-helperd: zram: {e}");
            }
        });
    }
}

/// Emit PropertiesChanged for an object whose snapshot changed.
async fn watch<T: zbus::object_server::Interface + Snapshot>(conn: &zbus::Connection, path: &'static str, last: &mut HashMap<&'static str, String>) {
    let Ok(iface) = conn.object_server().interface::<_, T>(path).await else { return };
    let snap = iface.get().await.snapshot();
    if last.get(path) != Some(&snap) {
        if last.contains_key(path) {
            if let Ok(em) = SignalEmitter::new(conn, path) {
                invalidate(&em, T::IFACE, T::PROPS).await;
            }
        }
        last.insert(path, snap);
    }
}

async fn run(no_polkit: bool, session: bool) -> zbus::Result<()> {
    let cfg_path = config_path();
    let (cfg, migrated) = Config::load(&cfg_path);

    let mut features = Vec::new();
    let has_battery = f::battery_dir().is_some();
    let has_android = f::back_to_android_tool().is_some() || f::android_hash().is_some();
    let has_torch = f::torch_dir().exists();
    let has_ledring = f::ledring_dir().exists();
    let has_refresh = f::refresh_available();
    let has_gpu = f::gpu_dir().exists() || perf::cpu_limits_available();
    let has_usb = f::usb_wake().is_some() || f::gadget().is_some() || f::charger_wake().is_some();
    let has_touch = f::tap_wake().is_some();
    let has_boot = !tb323fu_helper_core::boot::partitions().is_empty();
    let has_thermal = f::thermal().is_some() || perf::thermal_profile_available();
    let has_kernel = tb323fu_helper_core::kernel::find_device().is_ok();
    let has_haptics = !tb323fu_helper_core::haptics::motors().is_empty();
    let has_memory = mem::unit_installed() || mem::declarative() || mem::status().device.is_some();
    for (on, name) in [(has_battery, "Battery"), (has_android, "Android"), (has_torch, "Torch"), (has_ledring, "LedRing"),
        (has_refresh, "Refresh"), (has_gpu, "Gpu"), (has_usb, "Usb"), (has_touch, "Touch"), (true, "EmergencyKey"), (true, "Diagnostics"), (true, "Camera"), (has_boot, "Boot"),
        (has_thermal, "Thermal"), (has_kernel, "Kernel"), (has_haptics, "Haptics"), (has_memory, "Memory")] {
        if on {
            features.push(name.to_string());
        }
    }

    let shared = Arc::new(Shared {
        charge_lock: Mutex::new(()),
        cfg: Mutex::new(cfg),
        cfg_path,
        no_polkit,
        features,
        firmware: Mutex::new(None),
        led: led::Led::default(),
        last_gpu: Mutex::new(None),
        ppd_profile: Mutex::new(None),
        rt: Mutex::new(Runtime::default()),
    });
    if migrated {
        shared.update(|_| {}); // write the defaults (+ migrated legacy values) once
    }
    apply_startup(&shared);
    if has_ledring {
        led::spawn(shared.clone());
    }

    let b = if session { zbus::connection::Builder::session()? } else { zbus::connection::Builder::system()? };
    let mut b = b.serve_at(ROOT, Helper(shared.clone()))?;
    if has_battery {
        b = b.serve_at(P_BATTERY, Battery(shared.clone()))?;
    }
    if has_android {
        b = b.serve_at(P_ANDROID, Android(shared.clone()))?;
    }
    if has_torch {
        b = b.serve_at(P_TORCH, Torch(shared.clone()))?;
    }
    if has_ledring {
        b = b.serve_at(P_LEDRING, LedRing(shared.clone()))?;
    }
    if has_refresh {
        b = b.serve_at(P_REFRESH, Refresh(shared.clone()))?;
    }
    if has_gpu {
        b = b.serve_at(P_GPU, Gpu(shared.clone()))?;
    }
    if has_usb {
        b = b.serve_at(P_USB, Usb(shared.clone()))?;
    }
    b = b.serve_at(P_EMERGENCY, EmergencyKey(shared.clone()))?;
    b = b.serve_at(P_DIAG, Diagnostics(shared.clone()))?;
    b = b.serve_at(P_CAMERA, Camera)?;
    if has_boot {
        b = b.serve_at(P_BOOT, Boot::new(shared.clone()))?;
    }
    let kern = kernel::Inner::new(shared.clone());
    if has_kernel {
        b = b.serve_at(kernel::P_KERNEL, kernel::Kernel(kern.clone()))?;
        // kernel-state may sit on another root: read it off the executor
        let k2 = kern.clone();
        std::thread::spawn(move || {
            k2.reload_state();
            k2.clean_staged();
        });
    }
    let hupd = selfupdate::Inner::new(shared.clone(), kern.clone());
    b = b.serve_at(selfupdate::P_HELPER_UPDATE, selfupdate::HelperUpdate(hupd))?;
    b = b.serve_at(mesa::P_MESA, mesa::Mesa(mesa::Inner::new(shared.clone(), kern.clone())))?;
    if has_thermal {
        b = b.serve_at(P_THERMAL, Thermal(shared.clone()))?;
    }
    if has_haptics {
        b = b.serve_at(P_HAPTICS, Haptics(shared.clone()))?;
    }
    if has_touch {
        b = b.serve_at(P_TOUCH, Touch(shared.clone()))?;
    }
    if has_memory {
        b = b.serve_at(P_MEMORY, Memory(shared.clone()))?;
    }
    let conn = b.name(BUS)?.build().await?;
    eprintln!("tb323fu-helperd {} on {} bus: {}", selfupdate::version(), if session { "session" } else { "system" },
        shared.features.join(" "));

    // Poller: LED ring and GPU follow, re-assert USB wake, and PropertiesChanged
    // for objects whose values changed underneath (charger plugged, kernel knob
    // written by someone else, ...). 5 s is enough for all of these.
    let mut last: HashMap<&'static str, String> = HashMap::new();
    loop {
        shared.profile_tick(&conn, false).await;
        shared.panel_tick();
        shared.haptics_tick();
        let now = Instant::now();
        shared.full_by_tick(now);
        shared.charge_tick(now);
        let want = shared.cfg().usb.wake;
        if f::usb_wake().is_some_and(|w| w != want) {
            let _ = f::set_usb_wake(want);
        }
        if let Some(cw) = shared.cfg().usb.charger_wake {
            if f::charger_wake().is_some_and(|w| w != cw) {
                let _ = f::set_charger_wake(cw);
            }
        }
        let want = shared.cfg().touch.tap_to_wake;
        if f::tap_wake().is_some_and(|w| w != want) {
            let _ = f::set_tap_wake(want);
        }
        if has_battery {
            let before = last.get(P_BATTERY).cloned();
            watch::<Battery>(&conn, P_BATTERY, &mut last).await;
            if before.is_some() && before.as_ref() != last.get(P_BATTERY) {
                if let Ok(em) = SignalEmitter::new(&conn, P_BATTERY) {
                    let _ = Battery::changed(&em).await;
                }
            }
        }
        if has_android { watch::<Android>(&conn, P_ANDROID, &mut last).await; }
        if has_torch { watch::<Torch>(&conn, P_TORCH, &mut last).await; }
        watch::<Camera>(&conn, P_CAMERA, &mut last).await;
        if has_ledring { watch::<LedRing>(&conn, P_LEDRING, &mut last).await; }
        if has_refresh { watch::<Refresh>(&conn, P_REFRESH, &mut last).await; }
        if has_gpu { watch::<Gpu>(&conn, P_GPU, &mut last).await; }
        if has_usb { watch::<Usb>(&conn, P_USB, &mut last).await; }
        if has_touch { watch::<Touch>(&conn, P_TOUCH, &mut last).await; }
        watch::<EmergencyKey>(&conn, P_EMERGENCY, &mut last).await;
        watch::<Diagnostics>(&conn, P_DIAG, &mut last).await;
        watch::<selfupdate::HelperUpdate>(&conn, selfupdate::P_HELPER_UPDATE, &mut last).await;
        if has_boot { watch::<Boot>(&conn, P_BOOT, &mut last).await; }
        if has_thermal { watch::<Thermal>(&conn, P_THERMAL, &mut last).await; }
        if has_haptics { watch::<Haptics>(&conn, P_HAPTICS, &mut last).await; }
        if has_memory { watch::<Memory>(&conn, P_MEMORY, &mut last).await; }
        if has_kernel {
            kern.poll_state();
            kern.auto_tick();
            watch::<kernel::Kernel>(&conn, kernel::P_KERNEL, &mut last).await;
        }
        async_io::Timer::after(Duration::from_secs(5)).await;
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.iter().any(|a| a == "--apply") {
        std::process::exit(selfupdate::apply_main(&args));
    }
    if args.iter().any(|a| a == "--mesa-boot-tick") {
        match tb323fu_helper_core::mesa::boot_tick(&tb323fu_helper_core::sys::path("/"), &mesa::boot_id()) {
            Ok(m) => println!("{m}"),
            Err(e) => {
                eprintln!("tb323fu-helperd: mesa: {e}");
                std::process::exit(1);
            }
        }
        return;
    }
    if args.iter().any(|a| a == "-h" || a == "--help") {
        println!("usage: tb323fu-helperd [--session] [--no-polkit]
       tb323fu-helperd --apply DIR --from VERSION --to VERSION [--rollback] [--session]   (started by HelperUpdate)
       tb323fu-helperd --mesa-boot-tick   (count this boot for the Mesa version on trial; the daemon does it when it starts)");
        return;
    }
    let no_polkit = args.iter().any(|a| a == "--no-polkit");
    let session = args.iter().any(|a| a == "--session");
    if no_polkit {
        eprintln!("tb323fu-helperd: WARNING: --no-polkit, every caller is authorized (tests only)");
    }
    if let Err(e) = zbus::block_on(run(no_polkit, session)) {
        eprintln!("tb323fu-helperd: {e}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn stall_rescue() {
        let root = std::env::temp_dir().join(format!("tb323fu-stall-{}", std::process::id()));
        let bat = root.join("sys/class/power_supply/qcom-battmgr-bat");
        let usb = root.join("sys/class/power_supply/qcom-battmgr-usb");
        fs::create_dir_all(&bat).unwrap();
        fs::create_dir_all(&usb).unwrap();
        fs::write(bat.join("type"), "Battery").unwrap();
        fs::write(bat.join("status"), "Not charging").unwrap();
        fs::write(bat.join("capacity"), "62").unwrap();
        fs::write(bat.join("charge_control_start_threshold"), "70").unwrap();
        fs::write(bat.join("charge_control_end_threshold"), "80").unwrap();
        fs::write(usb.join("type"), "USB").unwrap();
        fs::write(usb.join("online"), "1").unwrap();
        std::env::set_var("TB323FU_SYSFS_ROOT", &root);
        let s = Shared { cfg_path: root.join("helper.toml"), ..Default::default() };
        let now = Instant::now();
        let at = |secs| now + Duration::from_secs(secs);
        let tick = |secs| s.charge_tick(at(secs));
        let limits = || (f::charge_start().unwrap(), f::battery_info().unwrap().charge_limit);
        // A directory in place of the end threshold fails writes even as root.
        let end = bat.join("charge_control_end_threshold");
        let fail_write = || {
            fs::rename(&end, bat.join("end")).unwrap();
            fs::create_dir(&end).unwrap();
        };
        let writable = || {
            fs::remove_dir(&end).unwrap();
            fs::rename(bat.join("end"), &end).unwrap();
        };

        tick(0);
        tick(175);
        assert_eq!(limits(), (70, 80));
        s.update(|c| c.battery.stall_rescue = false);
        tick(180);
        assert_eq!(limits(), (70, 80), "rescue switched off before crossing");

        s.update(|c| c.battery.stall_rescue = true);
        tick(190);
        tick(365);
        assert_eq!(limits(), (70, 80));
        tick(370);
        assert_eq!(limits(), (50, 55));
        s.update(|c| c.battery.stall_rescue = false);
        fail_write();
        tick(375);
        writable();
        tick(379);
        assert_eq!(limits(), (50, 55), "stall restore must not retry before 5 s");
        tick(380);
        assert_eq!(limits(), (70, 80), "a temporary 55 % must still be restored");

        // Still not charging. No second crossing until the 30-minute cooldown ends.
        s.update(|c| c.battery.stall_rescue = true);
        tick(410);
        tick(415);
        tick(595);
        tick(2165);
        assert_eq!(limits(), (70, 80));
        tick(2170);
        assert_eq!(limits(), (50, 55));
        fail_write();
        tick(2175);
        writable();
        s.set_bypass(true).unwrap();
        tick(2180);
        assert_eq!(limits(), (52, 62), "limit Bypass owns the thresholds now");
        s.set_bypass(false).unwrap();
        assert_eq!(limits(), (70, 80));

        // A failed FullBy restore retries at +5 s, then backs off to +60 s.
        let clock = root.join("run/tb323fu-fake-clock");
        fs::create_dir_all(clock.parent().unwrap()).unwrap();
        s.update(|c| c.battery.full_by = "07:00".into());
        fs::write(&clock, "mon 06:30").unwrap();
        s.full_by_tick(at(2200));
        assert_eq!(limits(), (90, 100));
        fs::write(&clock, "mon 09:30").unwrap();
        fail_write();
        s.full_by_tick(at(2200));
        assert_eq!(limits(), (70, 100), "only the start threshold was restored");
        writable();
        tick(2204);
        assert_eq!(limits(), (70, 100), "must not retry before 5 s");
        fail_write();
        s.update(|c| c.battery.recharge_gap = 12);
        tick(2205);
        assert_eq!(limits(), (68, 100), "first retry runs at 5 s and hits end failure");
        writable();
        s.update(|c| c.battery.recharge_gap = 5);
        tick(2264);
        assert_eq!(limits(), (68, 100), "must not retry before 60 s backoff");
        tick(2265);
        assert_eq!(limits(), (75, 80), "retry after 60 s uses the current recharge gap");

        // Queue both writers behind the same lock. Whichever runs first,
        // the manual limit must survive the poll and the next one.
        let race_manual = |poll: fn(&Shared, Instant), secs, percent| {
            let before = limits();
            let ready = std::sync::Barrier::new(3);
            let (done, completed) = std::sync::mpsc::channel();
            std::thread::scope(|scope| {
                let guard = s.charge_lock.lock().unwrap();
                scope.spawn(|| {
                    ready.wait();
                    poll(&s, at(secs));
                    done.send(()).unwrap();
                });
                scope.spawn(|| {
                    ready.wait();
                    s.set_manual_limit(percent).unwrap();
                    done.send(()).unwrap();
                });
                ready.wait();
                assert_eq!(
                    completed.recv_timeout(Duration::from_millis(50)),
                    Err(std::sync::mpsc::RecvTimeoutError::Timeout)
                );
                assert_eq!(limits(), before);
                drop(guard);
            });
            assert_eq!(s.cfg().battery.charge_limit, percent);
            assert_eq!(limits(), (percent - 5, percent));
            tick(secs + 5);
            assert_eq!(limits(), (percent - 5, percent));
            let rt = s.rt.lock().unwrap();
            assert!(rt.arm.is_none() && rt.restore_retry.is_none());
        };

        // A manual charge limit cancels a restore even when the retry is due.
        fs::write(&clock, "tue 06:30").unwrap();
        s.full_by_tick(at(2300));
        assert_eq!(limits(), (95, 100));
        fs::write(&clock, "tue 09:30").unwrap();
        fail_write();
        s.full_by_tick(at(2300));
        writable();
        assert!(s.set_manual_limit(10).is_err());
        assert!(s.rt.lock().unwrap().restore_retry.is_some());
        race_manual(Shared::charge_tick, 2305, 65);

        // FullBy expires while the user changes the limit.
        fs::write(&clock, "wed 06:30").unwrap();
        s.full_by_tick(at(2400));
        assert_eq!(limits(), (95, 100));
        fs::write(&clock, "wed 09:30").unwrap();
        race_manual(Shared::full_by_tick, 2410, 80);
        assert!(!s.full_by_active());

        // Race the restore after crossing below the current charge.
        tick(4200);
        assert_eq!(limits(), (50, 55));
        race_manual(Shared::charge_tick, 4205, 78);

        // The next rescue is due. A manual limit must cancel the old stall
        // timer or supersede the temporary 55 % if the poll ran first.
        assert!(s.rt.lock().unwrap().stall_since.is_some());
        race_manual(Shared::charge_tick, 6000, 75);

        std::env::remove_var("TB323FU_SYSFS_ROOT");
        fs::remove_dir_all(root).unwrap();
    }
}
