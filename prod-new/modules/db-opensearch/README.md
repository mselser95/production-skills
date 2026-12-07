
## Pinned files (read this before changing a role or a limit)

`opensearch/conf/permissions.json` is pinned ONLY by a sha256 held inside `scripts/opensearch-check.sh`
(`conf/permissions.json does not match its pinned checksum`): a role change shows up as a diff of that one line
in review, and the live script compares the file to the security REST API in both directions. The same holds for
`conf/settings.table` and `conf/migration-limits.json` (template settings ranges, pinned names and patterns, ISM
actions and the minimum retention). Migrations are classified by `bootstrap/classify.py`, the ONE classifier the
check and the runner share. Destructive-lane operations (delete, alias remove or write-index move, a template or
policy replace that drops or shortens something, a reindex onto an existing index) need `destructive:true`,
`guard {index, max_docs}` naming the touched object, and `--destructive --expect-docs N` on the command line.
ISM attachment: a policy's `ism_template` attaches NEW indices (the first one and every rollover) as the ROLES OF THE USER WHO
CREATED THE POLICY (the migrator); the migrator therefore holds `indices:admin/opensearch/ism/managedindex` on the pinned family `app-orders-*` only (the live run attaches the rolled index with that narrow grant). Without it the
plugin logs "No index-level perm match for User [name=plugin] ... RolesChecked [migrator]" and every new index keeps `policy_id: null`.
The live script proves it by rolling `app-orders` over and polling `_plugins/_ism/explain` on 000002.
Manual lanes (not in the default gate): `scripts/tests/opensearch-neuter.sh` (every rule and every pin neutered one at a time) and
`scripts/tests/opensearch-live-mutants.sh` (hand mutants against the live stack, pre-flight stubbed in the COPY only).
