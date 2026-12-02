```markdown
### [SEC-1] <one-line title>
- **Severity:** Blocking | Major | Suggestion | Style
- **Confidence:** High | Medium | Low
- **Location:** `path/to/file.js:120-134`

<code snippet>

**Context:** Why this code exists: what the file or class is responsible for, what job this code
does for the work on the branch, and who consumes it. Do NOT describe the problem here. Write 3-6
sentences, grounded in code you have read. If the purpose is unclear, state plainly that the purpose
is unclear.

**Failure Scenario:** (REQUIRED when any ID in the heading is `LOG`, `COM`, or `DES`, OPTIONAL
otherwise)
The input, state, or expected behavior, then the wrong output, crash, or actual behavior. One or
two sentences.

**Issue Statement:** What is the problem and why is it a problem.

**Proposed Solution:** How the problem could be resolved, and why the proposed solution fixes it.
Propose ONE solution. If other fixes are also valid, name them in a separate sentence that starts
with "Alternatives:", joined by "or". A list of steps means steps that all happen; never use a
list for alternatives.

**Confidence Note:** (REQUIRED when Confidence is Medium or Low) Why confidence was not High and
what ambiguity or intent needs to be resolved in order to confirm status.
```
