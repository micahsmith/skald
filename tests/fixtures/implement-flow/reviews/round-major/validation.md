| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | Report follows symlinks out of the folder | Major | confirmed | mechanical | low | no | `wordstats/__main__.py` |
| DES-1 | Two ranking helpers | Suggestion | confirmed | mechanical | low | no | `wordstats/stats.py` |

<a id="sec-1"></a>
### [SEC-1] Report follows symlinks out of the folder
- Evidence: wordstats/__main__.py:6 shows the issue.

<a id="des-1"></a>
### [DES-1] Two ranking helpers
- Evidence: wordstats/stats.py:10 shows the issue.
