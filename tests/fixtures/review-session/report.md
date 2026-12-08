# Review: impl-example

- **Date:** 2026-12-08
- **Target:** `impl/example` at `0000000`
- **Base:** `main` (merge-base `5e01b7d`)
- **Spec:** `../../spec-2026-12-08.md`
- **Plan:** none

## What This Branch Does

The branch adds a session cache, a log level parser, and a second HTTP client that retries failed
requests.

## Summary

| Focus | Blocking | Major | Suggestion | Style |
| --- | --- | --- | --- | --- |
| Security | 1 | 2 | 0 | 0 |
| Logic | 0 | 1 | 0 | 0 |
| Design | 0 | 0 | 1 | 0 |

Blocking issues: SEC-1.

## Blocking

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

## Major

### [SEC-2] Session cache never expires
- **Severity:** Major
- **Confidence:** High
- **Location:** `src/cache.js:8`

**Context:** The cache holds one entry per session token.

**Issue Statement:** Entries stay in the map after the session ends, so memory grows with every
login.

**Proposed Solution:** Expire each entry after a TTL. Alternatives: cap the map with an LRU.

### [SEC-3] Session cookie lacks `Secure`
- **Severity:** Major
- **Confidence:** Medium
- **Location:** `src/session.js:18`

**Issue Statement:** The cookie can travel over plain HTTP.

**Proposed Solution:** Set `Secure` on the cookie.

**Confidence Note:** The proxy setup may already force HTTPS.

### [LOG-1] [LOG-2] Logger drops levels after `error | warn`
- **Severity:** Major
- **Confidence:** High
- **Location:** `src/log.js:30-41`

**Failure Scenario:** With `LOG_LEVELS=error|warn|info`, the logger prints no `info` lines.

**Issue Statement:** The level parser keeps only the first two levels.

**Proposed Solution:** Split on every `|`.

## Suggestion

### [DES-1] Two copies of the retry limit
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `src/http.js:12`, `src/retry.js:4`

**Issue Statement:** The new client sets its own retry limit, so the two limits can drift apart.

**Proposed Solution:** Read the limit from one constant in `src/retry.js`.

## Considered, Not Reported

| Candidate | Reviewer | Reason | Detail |
| --- | --- | --- | --- |
| Cache keys hold the raw token | Security | False | `src/cache.js:6` hashes the token first. |
