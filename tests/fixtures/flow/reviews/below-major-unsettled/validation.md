| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| LOG-1 | Counts include empty words | Suggestion | confirmed | mechanical | low | no | `wordstats/stats.py` |
| LOG-2 | Ties have no order | Suggestion | unclear | mechanical | low | no | `wordstats/stats.py` |

<a id="log-1"></a>
### [LOG-1] Counts include empty words
- Evidence: wordstats/stats.py:4 shows the issue.

<a id="log-2"></a>
### [LOG-2] Ties have no order
- Evidence: wordstats/stats.py:10 does not settle the issue.
