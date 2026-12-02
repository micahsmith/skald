# Review: impl/example

## Summary

The branch adds a session cache and a log rotation path. Five issues: one Blocking, three Major, and
one Suggestion.

## Triage

| ID | Title | Verdict | Judgment | Risk | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | README tells users to turn off certificate checks | confirmed-alt | mechanical | low | fixed | `README.md` | — |
| SEC-2 | Session cache never expires | confirmed | choice | medium | queued | `src/cache.js`, `test/cache.test.js` | User chose A. |
| SEC-3 | Session cookie lacks `Secure` | rejected | — | — | rejected | — | — |
| LOG-1, LOG-2 | Logger drops levels after `error \| warn` | confirmed | mechanical | low | queued | `src/log.js` | Retry after a blocked return. The first fixer wrote: The level parser in src/log.js also feeds src/config.js, so the named fix breaks config loading. |
| LOG-3 | Log file grows without bound | confirmed | mechanical | high | skipped | `src/log.js`, `src/rotate.js` | — |

## Issues

### [SEC-1] README tells users to turn off certificate checks
- **Severity:** Blocking
- **Confidence:** High
- **Location:** `README.md:12-15`

```markdown
### Local Setup
- Set `NODE_TLS_REJECT_UNAUTHORIZED=0` before you run the server.
```

**Context:** The README is the only setup guide for the project.

**Issue Statement:** The setup step turns off TLS certificate checks for every request the process
makes.

**Proposed Solution:** Delete the line.

- **Validation:** confirmed-alt
  - Evidence: README.md:14 sets NODE_TLS_REJECT_UNAUTHORIZED=0, and no other setup step needs it.
  - Fix: Delete the line from README.md, and document the --ca flag in its place.
- **Resolution:** fixed
  - Changed: `README.md`.
  - Tests: not run (the change is to docs only)
  - Note: Deleted the NODE_TLS_REJECT_UNAUTHORIZED line from README.md, and documented the --ca flag under Local Setup.

### [SEC-2] Session cache never expires
- **Severity:** Major
- **Confidence:** High
- **Location:** `src/cache.js:8`

**Context:** The cache holds one entry per session token.

**Issue Statement:** Entries stay in the map after the session ends, so memory grows with every
login.

**Proposed Solution:** Expire each entry after a TTL. Alternatives: cap the map with an LRU.

- **Validation:** confirmed
  - Evidence: src/cache.js:8 adds entries, and no code path removes them.
  - Options: (A) Expire each entry after a TTL. Simple, but stale entries live until the TTL ends. (B) Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.
  - Recommend: A — every caller already passes a timestamp.

### [SEC-3] Session cookie lacks `Secure`
- **Severity:** Major
- **Confidence:** Medium
- **Location:** `src/session.js:18`

**Issue Statement:** The cookie can travel over plain HTTP.

**Proposed Solution:** Set `Secure` on the cookie.

**Confidence Note:** The proxy setup may already force HTTPS.

- **Validation:** rejected
  - Evidence: src/session.js:21 sets Secure when the request is HTTPS.
- **Resolution:** rejected

### [LOG-1] [LOG-2] Logger drops levels after `error | warn`
- **Severity:** Major
- **Confidence:** High
- **Location:** `src/log.js:30-41`

**Failure Scenario:** With `LOG_LEVELS=error|warn|info`, the logger prints no `info` lines.

**Issue Statement:** The level parser keeps only the first two levels.

**Proposed Solution:** Split on every `|`.

- **Validation:** confirmed
  - Evidence: src/log.js:33 splits the level list on "|" and drops the rest.
  - Group: LOG-3

### [LOG-3] Log file grows without bound
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `src/log.js:50`

**Failure Scenario:** A server that runs for a month fills the disk with one log file.

**Issue Statement:** Nothing rotates the log file.

**Proposed Solution:** Rotate the file at 10 MB, and keep five old files.

- **Validation:** confirmed
  - Evidence: src/log.js:50 opens the file in append mode, and nothing rotates it.
- **Resolution:** skipped
  - Reason: The user accepts the risk.

## Considered, Not Reported

| Location | Candidate | Reason | Detail |
|---|---|---|---|
| `src/cache.js:20` | The cache is not thread-safe | False | Node runs the handler on one thread |
