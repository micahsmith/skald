# skald

Skills and hooks library for Claude Code and other agents.

The `experiment/skald-tool` branch holds `skald`, an experimental command-line program. The README
on that branch explains how to install it.

`main` also holds a `skald` crate, in `crates/skald`. It is a different program from the one on that
branch, but both have the same package and binary names. Installing one with `cargo install`
replaces the other. To install the experimental program, you MUST pass
`--branch experiment/skald-tool`.

## Installation

The `validate-review`, `fix-review`, and `merge-review` skills run `python3 scripts/triage.py`,
`write-plan` runs `python3 scripts/check-plan.py`, and `implement-flow` and `run-review-flow` each
run their own `python3 scripts/run.py`. These scripts need Python 3.11 or later.

### Claude Code

To install the plugin for the first time, run these commands:

```bash
claude plugin marketplace add https://github.com/micahsmith/skald
claude plugin install code-skillset@skald
```

To update the plugin, run these commands in order:

```bash
claude plugin marketplace update skald
claude plugin update code-skillset@skald
```

Restart Claude Code after an install or an update.

If you installed the skills from a `cc-loadout` marketplace, or copied `skills/` from `main`, use
the prompt below instead. It removes the old copy first.

### Other agents and old installations

Give this prompt to your agent. Each run replaces any earlier copy, so the same prompt also updates
the skills.

```text
Install the `code-skillset` skills from https://github.com/micahsmith/skald. Follow these steps in
order:

1. Remove every earlier installation of `code-skillset`, including cached copies and any `skald` or
   `cc-loadout` marketplace entry. Leave everything else in place.
2. If you are running in Claude Code, run these commands, then skip to step 5:
   `claude plugin marketplace add https://github.com/micahsmith/skald`
   `claude plugin install code-skillset@skald`
3. Otherwise, fetch the latest commit of the `dist` branch over HTTPS. Do not use `main`, where some
   skill files are incomplete. Install each directory under `skills/` as a user-level skill. Keep
   each directory name and its contents unchanged.
4. Register the hooks in `hooks/` of the same commit with your equivalent of a session-start hook.
   If you have no equivalent, skip the hooks. Ask for confirmation before editing any global
   instruction file.
5. Report the install location, what was installed, what was skipped, and whether the agent needs to
   be restarted.
```

## Hooks

The hooks add these guides to the context at the start of every session and every subagent.

| Guide | Purpose |
| --- | --- |
| `how-to-write-comments` | Rules for writing code comments and doc comments. |
| `how-to-write-prose` | Rules for technical writing that improve clarity and comprehension. |

## Skills

| Skill | Purpose |
| --- | --- |
| `bootstrap` | Apply preferred global settings. |
| `brainstorm` | Interview the user to reach alignment on design and requirements before work begins. |
| `cleanup-comments` | Delete unnecessary code comments and tighten the comments that remain. |
| `deep-review` | Review a branch in depth and write a consolidated report. |
| `fix-review` | Fix the validated issues in a review. |
| `handoff` | Compact the conversation into a handoff file. |
| `implement-flow` | Run a tiered plan on a new branch, with a review of each tier. |
| `run-review-flow` | Review a branch and validate its issues, except style issues; with `--fix`, also fix the issues and review the fixes. |
| `land-worktree` | Move a worktree's uncommitted changes onto another tree, then remove the worktree. |
| `merge-review` | Merge findings from another review into a `deep-review` report. |
| `validate-review` | Validate the issues in a review and record the verdicts. |
| `write-adr` | Record an architecture decision as a numbered, indexed ADR. |
| `write-plan` | Write an implementation plan in dependency tiers, with concrete tests. |
| `write-skill` | Write a new skill. |
| `write-spec` | Write a spec. |

## Source and build

`main` holds the source of the plugin. Some skill files share a block of text. The text of each
shared block lives once in `shared-blocks/<name>.md`. A skill file holds an empty marker pair in
place of each block it uses.

`cargo xtask build` fills in each marker pair and writes a standalone plugin to `target/plugin`.
`cargo xtask test` runs the tests. These commands need stable Rust with rustfmt and clippy.

On each push to `main`, CI runs `cargo xtask ci`, then `cargo xtask publish`. `cargo xtask ci`
checks the format, runs clippy, and runs the tests. `cargo xtask publish` builds the plugin and
commits the build output to the `dist` branch. Installs read `dist`.

Only CI writes to `dist`. Contributors MUST NOT edit `dist` or open pull requests against it.
