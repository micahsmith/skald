mod common;

use common::{read, workspace_root};
use xtask::DIST_BRANCH;

/// Counts the occurrences of `text` in the marketplace file that do not overlap.
fn occurrences(text: &str) -> usize {
    read(&workspace_root().join(".claude-plugin/marketplace.json"))
        .matches(text)
        .count()
}

#[test]
fn marketplace_ref_is_the_dist_branch() {
    assert_eq!(occurrences(&format!("\"ref\": \"{DIST_BRANCH}\"")), 1);
    assert_eq!(
        occurrences(&format!(
            "\"source\": {{\"source\": \"url\", \"url\": \"https://github.com/micahsmith/skald.git\", \"ref\": \"{DIST_BRANCH}\"}}"
        )),
        1
    );
}

#[test]
fn marketplace_names_each_plugin_once() {
    assert_eq!(occurrences("\"name\": \"skald\""), 1);
    assert_eq!(occurrences("\"name\": \"code-skillset\""), 1);
    assert_eq!(occurrences("\"source\": \"./\""), 0);
}
