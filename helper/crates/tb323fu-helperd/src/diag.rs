// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Joonhoe Kim
//! Diagnostics bundle: versions, last wake IRQ, the pstore archive (text records), the
//! previous boot's journal tail and this boot's kernel log head, with MAC and
//! IP addresses, Wi-Fi names, the device serial, the hostname and local user
//! names replaced, packed as a tarball under /var/lib/tb323fu/diagnostics.

use std::fs;
use std::net::Ipv6Addr;
use std::path::{Path, PathBuf};
use std::process::Command;
use tb323fu_helper_core::{features, sys};

pub const OUT_DIR: &str = "/var/lib/tb323fu/diagnostics";

fn cmd(args: &[&str]) -> String {
    Command::new(args[0])
        .args(&args[1..])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
        .unwrap_or_default()
}

fn is_hex(c: char) -> bool {
    c.is_ascii_hexdigit()
}

/// Replace xx:xx:xx:xx:xx:xx sequences.
fn strip_macs(s: &str) -> String {
    let c: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < c.len() {
        if i + 17 <= c.len()
            && (0..17).all(|k| if k % 3 == 2 { c[i + k] == ':' } else { is_hex(c[i + k]) })
            && (i + 17 == c.len() || !is_hex(c[i + 17]))
        {
            out.push_str("<mac>");
            i += 17;
        } else {
            out.push(c[i]);
            i += 1;
        }
    }
    out
}

/// Replace dotted IPv4 addresses.
fn strip_ipv4(s: &str) -> String {
    let c: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < c.len() {
        if c[i].is_ascii_digit() && (i == 0 || !(c[i - 1].is_ascii_digit() || c[i - 1] == '.')) {
            let mut j = i;
            let mut groups = 0;
            loop {
                let st = j;
                while j < c.len() && c[j].is_ascii_digit() && j - st < 3 {
                    j += 1;
                }
                if j == st {
                    break;
                }
                groups += 1;
                if groups == 4 || j >= c.len() || c[j] != '.' {
                    break;
                }
                j += 1;
            }
            // a trailing '.' ends a sentence unless another number follows
            let boundary = j >= c.len()
                || (!c[j].is_ascii_digit() && !(c[j] == '.' && j + 1 < c.len() && c[j + 1].is_ascii_digit()));
            if groups == 4 && boundary {
                out.push_str("<ip>");
                i = j;
                continue;
            }
        }
        out.push(c[i]);
        i += 1;
    }
    out
}

/// Validate whole addresses before the MAC and IPv4 passes can mask part of one.
fn strip_ipv6(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let word = |c: char| c.is_ascii_alphanumeric() || matches!(c, ':' | '_');
    for part in s.split_inclusive(|c| !word(c) && c != '.') {
        let mut addr = part.trim_end_matches(|c| !word(c));
        if addr.ends_with(':') && !addr.ends_with("::") {
            addr = &addr[..addr.len() - 1];
        }
        // Try the whole address first, then a field such as src:2001:db8::1.
        let valid = |s: &str| s.contains(':') && s.parse::<Ipv6Addr>().is_ok();
        if !valid(addr) {
            let Some((label, _)) = addr.split_once(':').filter(|(k, v)| {
                k.starts_with(|c: char| c.is_ascii_alphabetic()) && valid(v)
            }) else {
                out.push_str(part);
                continue;
            };
            out.push_str(label);
            out.push(':');
        }
        out.push_str("<ip>");
        out.push_str(&part[addr.len()..]);
    }
    out
}

/// Span of a quoted or bare Wi-Fi name after a field separator.
fn ssid_range(line: &str, start: usize) -> std::ops::Range<usize> {
    let (raw, val) = (&line[start..], line[start..].trim_start_matches([' ', '\t']));
    let from = line.len() - val.len();
    if let Some(q @ ('\'' | '"')) = val.chars().next() {
        let mut it = val[1..].char_indices();
        while let Some((i, c)) = it.next() {
            if c == '\\' {
                it.next();
            } else if c == q {
                // In 'James' Phone' the apostrophe is followed by whitespace,
                // but the next quote ends a word rather than starting a field.
                let rest = it.as_str();
                let closes_later = rest.split_once(q).is_some_and(|(before, _)| {
                    !before.is_empty() && !before.ends_with([' ', '\t', '=', ':'])
                });
                if rest.is_empty() || rest.starts_with([',', ';', ')', ']'])
                    || rest.starts_with(char::is_whitespace) && !closes_later
                {
                    return from + 1..from + 1 + i;
                }
            }
        }
        return from + 1..line.trim_end_matches(['\r', '\n']).len();
    }
    // Only a separate log field ends a bare name. Whitespace after SSID:
    // may precede a name containing '=' or an empty name followed by freq=.
    let text = if line[..start].ends_with('=') { raw } else { val };
    let field = text.split([',', ';', ')', ']', '\r', '\n']).next().unwrap();
    let mut end = 0;
    for token in field.split_inclusive([' ', '\t']) {
        if let Some((key, _)) = token.split_once('=') {
            if end > 0 && matches!(key,
                "freq" | "bssid" | "level" | "signal" | "id" | "flags" | "mode" | "key_mgmt" | "ssid" | "src" | "dst"
            ) {
                break;
            }
        }
        end += token.len();
    }
    from..from + field[..end].trim_matches([' ', '\t']).len()
}

fn strip_ssids(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for line in s.split_inclusive('\n') {
        let nm = line.contains("NetworkManager") || line.contains("(wifi)");
        let mut copied = 0;
        for (i, sep) in line.match_indices(['=', ':', ' ']) {
            let head = &line[..i];
            let hit = i >= copied && if sep == " " {
                line[i + 1..].starts_with(['\'', '"'])
                    && (head.ends_with("'ssid' value") || nm && [" connection", "access point", "policy: set"].iter().any(|k| head.ends_with(k)))
            } else {
                head.trim_end().rsplit(|c: char| !c.is_ascii_alphanumeric() && !matches!(c, '_' | '-')).next()
                    .is_some_and(|k| k.eq_ignore_ascii_case("ssid") || k.eq_ignore_ascii_case("essid"))
            };
            let name = if hit { ssid_range(line, i + 1) } else { continue };
            if !name.is_empty() {
                out.push_str(&line[copied..name.start]);
                out.push_str("<ssid>");
                copied = name.end;
            }
        }
        out.push_str(&line[copied..]);
    }
    out
}

fn secrets() -> Vec<(String, &'static str)> {
    let mut v = Vec::new();
    if let Some(s) = sys::read_opt(&sys::path("/proc/device-tree/serial-number")) {
        let s = s.trim_matches(char::from(0)).to_string();
        if s.len() >= 4 {
            v.push((s, "<serial>"));
        }
    }
    if let Some(h) = sys::read_opt(&sys::path("/etc/hostname")) {
        if h.len() >= 3 {
            v.push((h, "<host>"));
        }
    }
    if let Ok(pw) = fs::read_to_string(sys::path("/etc/passwd")) {
        for l in pw.lines() {
            let f: Vec<&str> = l.split(':').collect();
            if f.len() > 2 && f[2].parse::<u32>().map(|u| (1000..60000).contains(&u)).unwrap_or(false) && f[0].len() >= 3 {
                v.push((f[0].to_string(), "<user>"));
            }
        }
    }
    v
}

pub fn sanitize(s: &str, secrets: &[(String, &str)]) -> String {
    let network = strip_ipv6(&strip_ssids(s));
    let mut t = strip_ipv4(&strip_macs(&network));
    for (k, r) in secrets {
        t = t.replace(k.as_str(), r);
    }
    t
}

/// IRQ numbers are assigned at boot. Keep just the action names, not the CPU counters.
fn wakeup_report(irq: i64, interrupts: &str) -> String {
    let prefix = format!("{irq}:");
    let mut report = format!("pm_wakeup_irq {irq}");
    if let Some(row) = interrupts.lines().find_map(|s| s.trim_start().strip_prefix(&prefix)) {
        // The tablet kernel prints the trigger type before the (possibly shared) actions.
        let mut fields = row.split_whitespace();
        fields.find(|f| matches!(*f, "Edge" | "Level"));
        for name in fields {
            report.push(' ');
            report.push_str(name);
        }
    }
    report.push('\n');
    report
}

pub fn export(helper_version: &str) -> Result<PathBuf, String> {
    let out_dir = sys::path(OUT_DIR);
    fs::create_dir_all(&out_dir).map_err(|e| format!("{}: {e}", out_dir.display()))?;
    let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let work = out_dir.join(format!("work-{stamp}"));
    fs::create_dir_all(&work).map_err(|e| e.to_string())?;
    let sec = secrets();
    let put = |name: &str, body: &str| -> Result<(), String> {
        fs::write(work.join(name), sanitize(body, &sec)).map_err(|e| e.to_string())
    };
    let mut versions = format!("helper {helper_version}\nkernel {}\nseries {}\n", features::kernel_version(), features::series_tag());
    for (f, st) in features::firmware_check() {
        versions.push_str(&format!("firmware {f} {st}\n"));
    }
    put("versions.txt", &versions)?;
    if let Some(irq) = sys::read_i64(&sys::path("/sys/power/pm_wakeup_irq")).filter(|n| *n > 0) {
        let interrupts = sys::read_opt(&sys::path("/proc/interrupts")).unwrap_or_default();
        put("wakeup.txt", &wakeup_report(irq, &interrupts))?;
    }
    if let Some(check) = ["/usr/bin/tb323fu-check", "/usr/local/bin/tb323fu-check", "/run/current-system/sw/bin/tb323fu-check"].into_iter().find(|p| Path::new(p).exists()) {
        put("check.txt", &cmd(&[check]))?;
    }
    for p in features::pstore_files() {
        let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        if name.ends_with(".z") {
            continue; // compressed records: not readable text
        }
        if let Ok(bytes) = fs::read(&p) {
            put(&format!("pstore-{name}.txt"), &String::from_utf8_lossy(&bytes))?;
        }
    }
    put("journal-previous-boot.txt", &cmd(&["journalctl", "-b", "-1", "-n", "400", "--no-pager", "-o", "short-monotonic"]))?;
    let dmesg = cmd(&["dmesg"]);
    put("dmesg-head.txt", &dmesg.lines().take(400).collect::<Vec<_>>().join("\n"))?;
    let tarball = out_dir.join(format!("tb323fu-diagnostics-{stamp}.tar.gz"));
    let ok = Command::new("tar")
        .arg("-czf")
        .arg(&tarball)
        .arg("-C")
        .arg(&work)
        .arg(".")
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    let _ = fs::remove_dir_all(&work);
    if !ok {
        return Err("tar failed".into());
    }
    set_mode(&tarball, 0o644);
    Ok(tarball)
}

fn set_mode(p: &Path, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    let _ = fs::set_permissions(p, fs::Permissions::from_mode(mode));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn last_wakeup_matches_the_irq_column() {
        let table = "    CPU0  CPU1\n 1267:  267  0  msmgpio  42 Edge  NVT-ts-spi\n\
                     267:  4  1  pmic_arb  12 Edge  pmic_pwrkey\n\
                     42:   1  0  GICv3  267 Level  usb, wlan\n";
        assert_eq!(wakeup_report(267, table), "pm_wakeup_irq 267 pmic_pwrkey\n");
        assert_eq!(wakeup_report(1267, table), "pm_wakeup_irq 1267 NVT-ts-spi\n");
        assert_eq!(wakeup_report(42, table), "pm_wakeup_irq 42 usb, wlan\n");
        assert_eq!(wakeup_report(26, table), "pm_wakeup_irq 26\n");
        assert_eq!(wakeup_report(267, ""), "pm_wakeup_irq 267\n");
    }

    #[test]
    fn strips() {
        // documentation addresses (RFC 5737); the MAC is built so no literal one sits in the source
        let mac = ["02", "00", "5e", "10", "00", "01"].join(":");
        let s = sanitize(&format!("wlan {mac} got 203.0.113.5/24 v1.2.3 and 198.51.100.1"), &[("alice".into(), "<user>")]);
        assert_eq!(s, "wlan <mac> got <ip>/24 v1.2.3 and <ip>");
        assert_eq!(sanitize("user alice", &[("alice".into(), "<user>")]), "user <user>");
        assert_eq!(sanitize("with address 203.0.113.9.", &[]), "with address <ip>.");
        assert_eq!(sanitize("ver 1.2.3.4.5", &[]), "ver 1.2.3.4.5");
    }

    #[test]
    fn strips_ipv6_after_a_label() {
        let log = "src:2001:db8::1 dst:fe80::a%wlan0/64 via:::ffff:192.0.2.1. 12:34:56";
        assert_eq!(sanitize(log, &[]), "src:<ip> dst:<ip>%wlan0/64 via:<ip>. 12:34:56");
    }

    #[test]
    fn strips_ssids_containing_equals() {
        let log = "SSID: Lab=East\nSSID:\tMy Lab=East Wing freq=2412\nssid=Lab=East, level=-32";
        assert_eq!(sanitize(log, &[]), "SSID: <ssid>\nSSID:\t<ssid> freq=2412\nssid=<ssid>, level=-32");
        assert_eq!(sanitize("ssid= Lab=East src=2001:db8::1", &[]), "ssid= <ssid> src=<ip>");
    }

    #[test]
    fn strips_ssids_containing_quotes() {
        let log = r#"SSID='Bob's Wi-Fi' freq=2412
SSID='James' Phone' freq=5180
NetworkManager[1]: (wifi) connection 'Bob\'s Lab' access point 'Lab=East'
ESSID:"Lab \"East\"""#;
        let want = r#"SSID='<ssid>' freq=2412
SSID='<ssid>' freq=5180
NetworkManager[1]: (wifi) connection '<ssid>' access point '<ssid>'
ESSID:"<ssid>""#;
        assert_eq!(sanitize(log, &[]), want);
    }

    #[test]
    fn strips_ipv6_and_ssids() {
        let mac = ["02", "00", "5e", "10", "00", "01"].join(":");
        let tail = ["11", "22", "33", "44", "55", "66"].join(":");
        let log = format!("12:34:56 src=fe80::1%wlan0/64 dst=[2001:db8::a]:443 2001:DB8:{tail}, ::ffff:192.0.2.1.\n\
                           2001:db8::/64 via fe80::1: 0000:01:00.0\n\
                           (SSID='Test Lab' freq=5180) ssid=\"Test \\\"Lab\\\"\" bssid={mac} ssid=Test Lab freq=2412\n\
                           SSID:\t测试 网, level=-32\nESSID:\"Home Net\"\n\
                           NetworkManager[1]: Config: added 'ssid' value 'Test Lab'\n\
                           NetworkManager[1]: (wifi) connection 'Test Lab' access point 'Test Lab'\n\
                           NetworkManager[1]: policy: set 'Test Lab' (wlan0)\n");
        let want = "12:34:56 src=<ip>%wlan0/64 dst=[<ip>]:443 <ip>, <ip>.\n\
                    <ip>/64 via <ip>: 0000:01:00.0\n\
                    (SSID='<ssid>' freq=5180) ssid=\"<ssid>\" bssid=<mac> ssid=<ssid> freq=2412\n\
                    SSID:\t<ssid>, level=-32\nESSID:\"<ssid>\"\n\
                    NetworkManager[1]: Config: added 'ssid' value '<ssid>'\n\
                    NetworkManager[1]: (wifi) connection '<ssid>' access point '<ssid>'\n\
                    NetworkManager[1]: policy: set '<ssid>' (wlan0)\n";
        assert_eq!(sanitize(&log, &[]), want);
        let keep = "scan_ssid=1 ssid_len=7 ignore_broadcast_ssid=0 (ssid-not-found) SSID is required\n\
                    NetworkManager[1]: Config: added 'scan_ssid' value '1'\nssid= freq=2412\nSSID='' freq=5805";
        assert_eq!(sanitize(keep, &[]), keep);
    }
}
