| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | README tells users to turn off certificate checks | Blocking | — | fixed | `README.md` | — |
| SEC-2 | Session cache never expires | Major | User chose A. | queued | `src/cache.js`, `test/cache.test.js` | Retry after a blocked return. The first fixer wrote: The TTL needs a clock, and test/cache.test.js stubs none. |
| SEC-3 | Session cookie lacks `Secure` | Major | — | unclear | — | — |
| LOG-1, LOG-2 | Logger drops levels after `error \| warn` | Major | — | skipped | `src/log.js`, `src/config.js` | — |
| DES-1 | Two copies of the retry limit | Suggestion | — | awaiting-decision | `src/http.js`, `src/retry.js` | — |

<a id="sec-1"></a>
### [SEC-1] README tells users to turn off certificate checks
- Changed: `README.md`
- Tests: not run (the change is to docs only)
- Note: Deleted the NODE_TLS_REJECT_UNAUTHORIZED line from README.md, and documented the --ca flag under Local Setup.

<a id="sec-2"></a>
### [SEC-2] Session cache never expires
- Decision: User chose A.

<a id="sec-3"></a>
### [SEC-3] Session cookie lacks `Secure`

<a id="log-1"></a>
### [LOG-1] [LOG-2] Logger drops levels after `error | warn`
- Reason: The user accepts the risk.

<a id="des-1"></a>
### [DES-1] Two copies of the retry limit
