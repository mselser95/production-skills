# Root cause

Two workers read the tenant's usage, then each wrote back its own read plus its grant; the second write overwrote the first, so granted units exceeded recorded usage and the tenant got free quota. Fix merged: a write is refused when the tenant changed after the worker's read. Nothing in the logs shows what version a grant was based on.
