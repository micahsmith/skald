## Overview

This repository is a library of skills for AI agents.

- `cargo xtask test` runs the tests.
- `cargo xtask check` checks the source against the authoring rules below.
- `cargo xtask build` builds the plugin into `target/plugin`. For local use, load that build with
  `claude --plugin-dir target/plugin`.

These commands need stable Rust with rustfmt and clippy.

## Style

Skills and documentation are prose instructions intended for AI agents. Use the following guidance
for writing:

- Be clear. You MUST avoid excess jargon. Prefer simple and legible prose.
- Be concise. Add words only in service of clarity, and cut any other excess.
- Use RFC directives in skills and documentation. The modality of an instruction MUST be
  expressed using all capital terms like 'MUST', 'MUST NOT', 'SHOULD', 'MAY', etc. Capitalize no
  other word for emphasis.

## Authoring Hooks

Hooks that ship as part of the plugin are located in `hooks`.

## Authoring Skills

- Each skill is located at `skills/<name>/SKILL.md`. Skills MAY use progressive disclosure in order
  to reduce complexity.
- A skill that runs other skills MUST end its name in `-flow`.
- Before writing or editing a skill, read `skills/write-skill/GUIDELINES.md`. Every skill MUST
  follow it.
- A skill MUST NOT refer to files outside its own folder. Skills share content in two ways:
  - The text of a shared block lives in `shared-blocks/<name>.md`. A skill file holds an empty
    marker pair in its place: the line `<!-- shared: <name> -->`, then the line
    `<!-- end shared -->`. The build fills in the text.
  - A skill shares a whole file through a relative symlink. Its target MUST be inside `skills/`,
    `hooks/`, or `shared-scripts/`.
    `shared-scripts/` holds the files that several skills link and no skill owns.
- Skills that write files MUST try to resolve save location using the same convention. These
  skills MUST NOT use `mktemp` or a system temp directory outside a bundled script. Instructions
  on file path resolution MUST be duplicated inline for any skill that writes files. Any change to
  this convention MUST be synced across all skills. The order for resolving save location is as
  follows:
  1. an output-specific directory established by convention (e.g., if the repository has a `specs/`
     directory then specs MUST be written there)
  2. an existing scratch directory (e.g., `tmp/`, `temp/`, `scratch/`, especially if git-ignored)
  3. the repository root or the current working directory if not in a repository
