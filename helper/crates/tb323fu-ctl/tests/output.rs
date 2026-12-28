// SPDX-License-Identifier: GPL-3.0-or-later
use std::os::unix::process::ExitStatusExt;
use std::process::Command;

#[test]
fn closed_stdout_pipe() {
    let (reader, writer) = std::io::pipe().unwrap();
    drop(reader);
    let output = Command::new(env!("CARGO_BIN_EXE_tb323fu-ctl"))
        .arg("--help")
        .stdout(writer)
        .output()
        .unwrap();
    assert_eq!(output.status.signal(), Some(libc::SIGPIPE));
    assert!(output.stderr.is_empty());
}
