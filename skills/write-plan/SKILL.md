---
name: write-plan
description: Create an implementation plan from a spec or design, with units of work in dependency tiers, the fixtures that tests use, and concrete tests tied to acceptance criteria.
disable-model-invocation: true
---

Create an implementation plan from a spec, or from a design given in the conversation. A full spec
file is the preferred input, but it is OPTIONAL. If you lack the context to create a plan, use
`/brainstorm` and `/write-spec` first.

Plans MAY include code and implementation details, but only when the plan cannot otherwise be
executed successfully. Leave most implementation to the executing agent. The executor writes the
code. The plan constrains only the choices that are costly to get wrong or that would drift from the
agreed design.

## Process

1. **Explore.** Read any relevant code, tests, and documentation. You MUST understand the layers of
   code the work crosses, the standards and patterns to follow, and how tests are written and run.
   Explore until you can define units, tiers, interfaces, fixtures, and concrete tests.
2. **Draft Tiers.** Group the units, fixtures, and tests of the work into tiers (see "Tiers").
3. **Interview & Iterate.** Present the draft, and name its start branch (see "Start Branch"). When
   there is no spec, also confirm the plan's acceptance criteria. Confirm with the user before
   proceeding further. To resolve gaps, ask one question at a time.
4. **Write.** Create the plan file (see "Output").
5. **Review.** Check the draft and fix problems inline (see "Self-Review").
6. **Report.** Report the plan file path and a short summary of its contents.

## Plan Structure

A plan has these parts, in this order:

1. **Header.** A `# Plan: <feature>` title, a `**Goal.**` line with one sentence, a `**Spec.**`
   line with a relative link to the spec or `None`, a `**Start branch.**` line, and a tier table
   with one row per tier that lists the unit IDs of that tier.
2. **Acceptance Criteria.** Only when the spec is `None`, an `## Acceptance Criteria` section. A
   plan with a spec link MUST NOT have this section. Its criteria come from the conversation and
   follow `write-spec`'s rules: each is binary and observable, and carries an `AC-<n>` label, as in
   `- **AC-1.** A March download holds only the March invoices. (FR-2)`.
3. **Tiers.** One section per tier, headed `## Tier <n>: <what the tier delivers>`, numbered from 1
   in order (see "Tiers").

Other `##` sections MAY appear, such as shared decisions. They hold no units, fixtures, or tests. A
plan MUST hold no execution protocol and no completion sentinel, because the executor owns both.

### Start Branch

The start branch is the branch the work starts from. Use the first of these that exists:

1. The branch the user or the spec names. A stacked feature names its parent branch.
2. The base branch that the project guidance in your context names, such as a `Base branch: dev`
   line in `CLAUDE.md`.
3. The current branch.

### Tiers

Every unit that a unit depends on MUST sit in an earlier tier. You choose each unit's tier. A unit
with no dependencies MAY sit late, such as a README change. If the current code would make the
feature units hard to build, add a **prefactoring** unit to the first tier. A prefactoring unit
restructures code without changing its behavior. Add it only when two or more feature units would otherwise change the same code.

Each tier section MUST hold `### Units`, `### Fixtures`, and `### Tests`, in that order, and no
other `###` subsection. Units and Tests MUST each hold at least one entry. Fixtures holds the line
`None.` when the tier defines no new fixture. Number unit, fixture, and test IDs across the whole
plan, not per tier. Define each ID exactly once. ID numbers MAY skip values.

Each entry is a `####` heading and its fields, in the order the example below shows. Each field is
a list item that starts with the field's bold name and a period. Indent each continuation line.

- **Unit** (`#### U<n>. <title>`). **Depends on** lists unit IDs separated by commas, or `None`.
  **What to build** states the behavior, constraints, and invariants. **Interfaces** states the
  signatures and contracts that the code MUST satisfy.
- **Fixture** (`#### F<n>. <name>`). **Sets up**, **Inputs**, and **Returns**. Define it in the
  first tier whose tests use it. Later tiers refer to it by ID.
- **Test** (`#### T<n>. <name>`). **Cites** lists `AC-<n>` IDs, unit IDs, or both, separated by
  commas. **Setup** names each fixture it uses by its ID. **Action** gives concrete inputs, and
  **Expected** gives the observable result with concrete values. **Kind** is exactly one of these:
  - `automated`: the test runs with the project's test command.
  - `agent`: an agent runs the test's steps and records what it observed beside the expected result.
  - `human`: the test needs a person. The executor lists the test for the user.

A test that cites a unit is an interface test. It MUST sit in the latest tier of the units it cites.
A test that cites only criteria is an acceptance test. It MUST sit in the first tier that has built
everything the test exercises. Every acceptance criterion MUST be cited by at least one test. Tests
MUST cover happy paths, edge cases, and error cases. Do not write test code.

An excerpt of a plan, with tier 2 left out:

```markdown
# Plan: Invoice export

**Goal.** Users download the invoices of one month as a CSV file.
**Spec.** [spec-2026-03-02.md](spec-2026-03-02.md)
**Start branch.** `main`

| Tier | Units |
| --- | --- |
| 1 | U1 |
| 2 | U2, U3 |

## Tier 1: Invoices of a month load from the database

### Units

#### U1. Query invoices by month

- **Depends on.** None
- **What to build.** Load the invoices of one user and one month, oldest first.
- **Interfaces.** `invoices_for(user_id, month) -> list[Invoice]`. An empty month returns `[]`.

### Fixtures

#### F1. A user with invoices in two months

- **Sets up.** A database with one user, two invoices in March 2026, and one in April 2026.
- **Inputs.** None.
- **Returns.** The user ID, and the invoice IDs by month.

### Tests

#### T1. Only the invoices of the month load

- **Cites.** AC-1, U1
- **Kind.** automated
- **Setup.** F1.
- **Action.** Call `invoices_for` with the user ID and `2026-03`.
- **Expected.** It returns the two March invoices, oldest first.
```

## Output

### Save Location

Resolve the base directory for the plan as follows:

1. **Spec Directory.** If a spec for this work exists, write the plan into the same directory as the
   spec.
2. **Conventional Spec Directory.** If a directory conventionally used for plans or specs already
   exists (`plans/`, `specs/`, `prds/`, or similar), use it.
3. **Scratch Directory.** Otherwise, if an existing scratch directory is present at the repository
   root (`tmp/`, `temp/`, `scratch/`, or similar, especially if git-ignored), use it.
4. **Fallback.** Otherwise, use the repository root, or the current working directory if not in a
   repository.

If no spec exists, create a new directory inside the resolved base directory. Name the new directory
in kebab-case, using at most four words that describe the work. Write the plan there.

Use `mktemp` or a system temp directory only inside a script bundled with this skill.

### Filename

Create the file named `plan-<date>.md`, where `<date>` is the output of `date +%F`.

### Splitting

The default SHOULD be a single file. If the plan grows very large (>1500 lines), split the plan into
one sibling file per tier named `plan-<date>-t<n>.md` and keep the `plan-<date>.md` as the
**index**. The index holds the header, the tier table, and the acceptance criteria when the spec is
`None`. It also links every tier file. Do not pre-split small plans.

## Self-Review

Before the final report, run `python3 scripts/check-plan.py <plan>` on the plan file, or on the
index of a split plan. Fix every line it prints, and run it again until it prints nothing. If it
exits 2, report its message to the user, and state that the structural check did not run. Then
answer each question yes or no, and fix every "no":

1. Does each acceptance test sit in the first tier that builds what it exercises?
2. Can each test's setup be built from the contracts of its fixtures alone?
3. Does each test state concrete expected values?
4. Do the tests cover edge and error cases?
5. Does each Interfaces field agree with the spec?
6. Is the plan free of placeholders and TODOs?

<!-- shared: consistency-check -->

Then check for inconsistencies. Answer each question yes or no, and fix every "no":

1. Do all statements about the same behavior give the same rule? Compare tables, examples, and tests
   with the text, and compare a plan with its spec.
2. Does each list of states, values, or cases name every one that can occur?
3. For each step that can stop, run again, or run twice at once, does the text say what happens to
   the state that the step finds?
4. Does each "as today" or "as in X" hold in the new context? Read the behavior that it refers to.
5. Does each existing term keep its definition, or does the text state the new one?
6. Can each test or acceptance criterion fail? Name a wrong behavior that it would catch.

<!-- end shared -->

The user will review the file conversationally.

## Tests

Tests MAY be either unit or integration tests. Tests MAY verify either behavior or properties.
Complicated mocking often indicates that the unit under test needs refactoring. Write every test to
verify current state and behavior. Delete any test that only confirms behavior changed from an
earlier state of the codebase. Remove such tests before you report completion.
