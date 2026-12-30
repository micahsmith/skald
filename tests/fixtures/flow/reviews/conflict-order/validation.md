| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| LOG-1 | Report drops the last word | Major | unclear | — | — | — | — |
| LOG-2 | Counts include empty words | Suggestion | confirmed | mechanical | low | yes | `wordstats/stats.py` |

<a id="log-1"></a>
### [LOG-1] Report drops the last word
- Evidence: wordstats/__main__.py:14 may show the issue, but no caller settles it.

<a id="log-2"></a>
### [LOG-2] Counts include empty words
- Evidence: wordstats/stats.py:4 shows the issue.
- Deviates: yes — plan U2 states this interface.
