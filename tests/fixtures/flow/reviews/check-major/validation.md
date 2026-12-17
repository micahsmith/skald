| ID | Title | Severity | Verdict | Judgment | Risk | Deviates | Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SEC-1 | grep pattern `a\\|b` is GNU-only | Major | confirmed | mechanical | low | no | `wordstats/__main__.py` |

<a id="sec-1"></a>
### [SEC-1] grep pattern `a\\|b` is GNU-only
- Evidence: wordstats/__main__.py:6 shows the issue.
