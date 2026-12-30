| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| LOG-1 | Report drops the last word | Major | confirmed | mechanical | low | no | `wordstats/__main__.py` |
| LOG-2 | Counts include empty words | Major | confirmed | mechanical | low | yes | `wordstats/stats.py` |

<a id="log-1"></a>
### [LOG-1] Report drops the last word
- Evidence: wordstats/__main__.py:14 shows the issue.

<a id="log-2"></a>
### [LOG-2] Counts include empty words
- Evidence: wordstats/stats.py:4 shows the issue.
- Deviates: yes — plan U2 states this interface.
