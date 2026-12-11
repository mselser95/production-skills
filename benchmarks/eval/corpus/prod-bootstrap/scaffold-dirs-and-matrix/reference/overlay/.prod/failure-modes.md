# failure modes

| capability | scenario | status |
|---|---|---|
| store | write conflict | untested |
| store | connection loss | untested |
| store | partial commit | not-applicable |
| mail | timeout after send | untested |
| mail | duplicate delivery | untested |
| mail | 5xx burst | untested |
| queue | redelivery of a consumed message | untested |
| queue | gap in sequence | untested |
| queue | poison message | untested |
