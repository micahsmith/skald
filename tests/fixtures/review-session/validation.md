| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | README tells users to turn off certificate checks | Blocking | confirmed-alt | mechanical | low | no | `README.md` |
| SEC-2 | Session cache never expires | Major | confirmed | choice | medium | no | `src/cache.js`, `test/cache.test.js` |
| SEC-3 | Session cookie lacks `Secure` | Major | unclear | — | — | — | — |
| LOG-1, LOG-2 | Logger drops levels after `error \| warn` | Major | confirmed | mechanical | high | no | `src/log.js`, `src/config.js` |
| DES-1 | Two copies of the retry limit | Suggestion | confirmed | design | low | yes | `src/http.js`, `src/retry.js` |

<a id="sec-1"></a>
### [SEC-1] README tells users to turn off certificate checks
- Evidence: README.md:14 sets NODE_TLS_REJECT_UNAUTHORIZED=0, and no other setup step needs it.
- Fix: Delete the line from README.md, and document the --ca flag in its place.

<a id="sec-2"></a>
### [SEC-2] Session cache never expires
- Evidence: src/cache.js:8 adds entries, and no code path removes them.
- Options: (A) Expire each entry after a TTL. Simple, but stale entries live until the TTL ends. (B) Cap the map with an LRU. Bounded memory, but hot entries can be evicted under load.
- Recommend: A — every caller already passes a timestamp.

<a id="sec-3"></a>
### [SEC-3] Session cookie lacks `Secure`
- Evidence: src/session.js:21 sets Secure only when NODE_ENV is production, and no deploy file sets NODE_ENV.

<a id="log-1"></a>
### [LOG-1] [LOG-2] Logger drops levels after `error | warn`
- Evidence: src/log.js:33 splits the level list on "|" and keeps two parts, and src/config.js reads the same list.

<a id="des-1"></a>
### [DES-1] Two copies of the retry limit
- Evidence: src/http.js:12 and src/retry.js:4 each set a retry limit of 3.
- Deviates: yes — spec §5 TD-3 gives each client its own retry limit.
