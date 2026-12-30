| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| LOG-1 | Counts include empty words | Suggestion | — | blocked | `wordstats/stats.py` | — |
| LOG-2 | Ties have no order | Suggestion | — | unclear | `wordstats/stats.py` | — |

<a id="log-1"></a>
### [LOG-1] Counts include empty words
- Tests: `python3 -m unittest tests.test_log` — failed
- Reason: The test still fails after the fix.

<a id="log-2"></a>
### [LOG-2] Ties have no order
