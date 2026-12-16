| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| LOG-3 | Report drops the last word | Critical | — | blocked | `wordstats/__main__.py` | — |
| STY-1 | Long function | Style | — | fixed | `wordstats/words.py` | — |

<a id="log-3"></a>
### [LOG-3] Report drops the last word
- Tests: `python3 -m unittest tests.test_log` — failed
- Reason: The test still fails after the fix.

<a id="sty-1"></a>
### [STY-1] Long function
- Changed: `wordstats/words.py`
- Tests: `python3 -m unittest tests.test_sty` — passed
- Note: Changed wordstats/words.py as the report proposes.
