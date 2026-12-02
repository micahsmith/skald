# Review: impl/example

## Summary

The branch adds a session cache and a log rotation path. Five issues: one Blocking, three Major, and
one Suggestion.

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

### [LOG-3] Log file grows without bound
- **Severity:** Suggestion
- **Confidence:** High
- **Location:** `src/log.js:50`

**Failure Scenario:** A server that runs for a month fills the disk with one log file.

**Issue Statement:** Nothing rotates the log file.

**Proposed Solution:** Rotate the file at 10 MB, and keep five old files.

## Considered, Not Reported

| Location | Candidate | Reason | Detail |
|---|---|---|---|
| `src/cache.js:20` | The cache is not thread-safe | False | Node runs the handler on one thread |
