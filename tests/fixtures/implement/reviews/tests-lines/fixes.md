| ID | Title | Severity | Decision | Status | Files Touched | Note |
| --- | --- | --- | --- | --- | --- | --- |
| STY-1 | Long function | Style | — | fixed | `wordstats/words.py` | — |
| STY-2 | Short variable names | Style | — | fixed | `wordstats/stats.py` | — |
| STY-3 | Magic number for the report size | Style | — | fixed | `wordstats/__main__.py` | — |
| STY-4 | Comment repeats the code | Style | — | fixed | `wordstats/words.py` | — |
| STY-5 | Unsorted imports | Style | — | fixed | `wordstats/__main__.py` | — |

<a id="sty-1"></a>
### [STY-1] Long function
- Changed: `wordstats/words.py`
- Tests: python3 -m unittest tests.a — passed
- Note: Changed wordstats/words.py as the report proposes.

<a id="sty-2"></a>
### [STY-2] Short variable names
- Changed: `wordstats/stats.py`
- Tests: `python3 -m unittest tests.a` — passed
- Note: Changed wordstats/stats.py as the report proposes.

<a id="sty-3"></a>
### [STY-3] Magic number for the report size
- Changed: `wordstats/__main__.py`
- Tests: none — not run (no test covers the change)
- Note: Changed wordstats/__main__.py as the report proposes.

<a id="sty-4"></a>
### [STY-4] Comment repeats the code
- Changed: `wordstats/words.py`
- Tests: not run (docs only)
- Note: Changed wordstats/words.py as the report proposes.

<a id="sty-5"></a>
### [STY-5] Unsorted imports
- Changed: `wordstats/__main__.py`
- Tests: `python3 -m unittest tests.b` — passed
- Tests: `grep -c 'a\|b' log.txt` — passed
- Note: Changed wordstats/__main__.py as the report proposes.
