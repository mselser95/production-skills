# Root cause

The error path returned without giving the connection back. Each failing request leaked one connection until none were left. Fix merged: the connection is released on the error path as on the success path. Requests that completed normally always released theirs.
