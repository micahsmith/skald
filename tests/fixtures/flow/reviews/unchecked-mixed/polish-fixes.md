| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| DES-1 | Two ranking helpers | Suggestion | — | fixed | `wordstats/stats.py` | — |
| STY-1 | Long function | Style | — | fixed | `wordstats/words.py` | — |
| STY-2 | Terse name | Style | — | declined | — | — |

<a id="des-1"></a>
### [DES-1] Two ranking helpers
- Changed: `wordstats/stats.py`
- Tests: `python3 -m unittest tests.test_des` — passed
- Note: Changed wordstats/stats.py as the report proposes.

<a id="sty-1"></a>
### [STY-1] Long function
- Changed: `wordstats/words.py`
- Tests: `python3 -m unittest tests.test_sty` — passed
- Note: Split the function.

<a id="sty-2"></a>
### [STY-2] Terse name
- Reason: The name follows the module's convention.
