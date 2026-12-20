| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | Report follows symlinks out of the folder | Major | — | fixed | `wordstats/__main__.py` | — |
| DES-1 | Two ranking helpers | Suggestion | — | fixed | `wordstats/stats.py` | — |

<a id="sec-1"></a>
### [SEC-1] Report follows symlinks out of the folder
- Changed: `wordstats/__main__.py`
- Tests: `python3 -m unittest tests.test_sec` — passed
- Note: Changed wordstats/__main__.py as the report proposes.

<a id="des-1"></a>
### [DES-1] Two ranking helpers
- Changed: `wordstats/stats.py`
- Tests: `python3 -m unittest tests.test_des` — passed
- Note: Changed wordstats/stats.py as the report proposes.
