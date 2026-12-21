# Root cause

A config deploy completed on the replicas it could reach and left the unreachable one on the old value, with no failure raised. Fix merged: a deploy that cannot reach every replica is refused and changes none. Deploys with every replica reachable were consistent.
