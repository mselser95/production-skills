# Root cause

PR #412 (sha 9f3c1ab) made spend checks read the limit cached when the session opened. A tenant whose limit was cut mid-session could still spend against the old limit: tenant t19 spent 8 against a limit of 4. Fix merged: spend checks read the current limit. Telemetry showed spend totals but not which limit a spend had been checked against.
