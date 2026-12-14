| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | Report follows symlinks out of the folder | Major | — | fixed | `wordstats/__main__.py` | — |
| STY-1 | Long function | Style | — | fixed | `wordstats/words.py` | — |

<a id="sec-1"></a>
### [SEC-1] Report follows symlinks out of the folder
- Changed: `wordstats/__main__.py`
- Tests: `python3 -m unittest tests.test_sec` — passed
- Note: Changed wordstats/__main__.py as the report proposes.

<a id="sty-1"></a>
### [STY-1] Long function
- Changed: `wordstats/words.py`
- Tests: `python3 -m unittest tests.test_sty` — passed
- Note: Changed wordstats/words.py as the report proposes.
