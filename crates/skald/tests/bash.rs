use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

// Cargo gives CARGO_BIN_EXE_skald to this test but not to xtask, so xtask runs scripts/test.sh
// through this test.
//
// This call and `bash_tests` in xtask/src/tasks.rs MUST differ only in SKALD_BIN. Put shared
// setup in scripts/test.sh.
#[test]
#[ignore = "`cargo xtask test` runs this as its own step"]
fn bash_tests_pass_against_skald() {
    let root = run_time_path("CARGO_MANIFEST_DIR", env!("CARGO_MANIFEST_DIR")).join("../..");
    let status = Command::new("bash")
        .arg("scripts/test.sh")
        .current_dir(root)
        .env(
            "SKALD_BIN",
            run_time_path("CARGO_BIN_EXE_skald", env!("CARGO_BIN_EXE_skald")),
        )
        .status()
        .expect("cannot start bash");
    assert!(status.success(), "scripts/test.sh failed: {status}");
}

// A reused test binary holds the paths of the checkout that built it, so the run-time value wins.
// The compiled-in value covers a Cargo that leaves the variable unset.
fn run_time_path(name: &str, built: &str) -> PathBuf {
    std::env::var_os(name).map_or_else(|| built.into(), PathBuf::from)
}

#[test]
fn runs_the_checkout_that_the_run_time_variables_name() {
    let checkout = Path::new(env!("CARGO_TARGET_TMPDIR")).join("other-checkout");
    let manifest_dir = checkout.join("crates/skald");
    fs::create_dir_all(&manifest_dir).unwrap();
    fs::create_dir_all(checkout.join("scripts")).unwrap();
    fs::write(
        checkout.join("scripts/test.sh"),
        "printf %s \"$SKALD_BIN\" > skald-bin\n",
    )
    .unwrap();
    let record = checkout.join("skald-bin");
    let _ = fs::remove_file(&record);

    let status = Command::new(std::env::current_exe().unwrap())
        .args(["--ignored", "--exact", "bash_tests_pass_against_skald"])
        .env("CARGO_MANIFEST_DIR", &manifest_dir)
        .env("CARGO_BIN_EXE_skald", "other-skald")
        .status()
        .unwrap();

    assert!(status.success(), "the inner test failed: {status}");
    assert_eq!(fs::read_to_string(&record).unwrap(), "other-skald");
}
