use std::path::Path;
use std::process::Command;

// Cargo sets CARGO_BIN_EXE_skald for integration tests only, so this run cannot start from xtask.
#[test]
#[ignore = "`cargo xtask test` runs this as its own step"]
fn bash_tests_pass_against_skald() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let status = Command::new("bash")
        .arg("scripts/test.sh")
        .current_dir(root)
        .env("SKALD_BIN", env!("CARGO_BIN_EXE_skald"))
        .status()
        .expect("cannot start bash");
    assert!(status.success(), "scripts/test.sh failed: {status}");
}
