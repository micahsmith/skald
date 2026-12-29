| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| DES-1 | Two ranking helpers | Suggestion | confirmed | mechanical | low | no | `wordstats/stats.py` |
| DES-2 | Counts kept in a list | Suggestion | confirmed | choice | low | no | `wordstats/stats.py` |

<a id="des-1"></a>
### [DES-1] Two ranking helpers
- Evidence: wordstats/stats.py:10 shows the issue.

<a id="des-2"></a>
### [DES-2] Counts kept in a list
- Evidence: wordstats/stats.py:4 shows the issue.
- Options: (A) Count with a dict. (B) Keep the list and sort it once.
- Recommend: A — it is the smaller change.
