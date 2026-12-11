# Root cause

The standby cache copy is refreshed on reads but a write only invalidated the primary cache. After the failover the standby copy was promoted and served the value from before the write. Fix merged: a write also drops the key from the standby copy. A failover logs only started and done; nothing says how old the promoted copy was.
