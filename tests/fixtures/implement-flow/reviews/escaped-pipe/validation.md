| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | grep pattern `a\\|b` is GNU-only | Blocking | confirmed | mechanical | low | no | `wordstats/__main__.py` |
| STY-1 | Long function | Style | confirmed | mechanical | low | no | `wordstats/words.py` |

<a id="sec-1"></a>
### [SEC-1] grep pattern `a\\|b` is GNU-only
- Evidence: wordstats/__main__.py:6 shows the issue.

<a id="sty-1"></a>
### [STY-1] Long function
- Evidence: wordstats/words.py:1 shows the issue.
