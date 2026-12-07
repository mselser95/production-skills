
## Pinned files (read this before changing a role or a limit)

`opensearch/conf/permissions.json` is pinned ONLY by a sha256 held inside `scripts/opensearch-check.sh`
(`conf/permissions.json does not match its pinned checksum`): a role change shows up as a diff of that one line
in review, and the live script compares the file to the security REST API in both directions. The same holds for
`conf/settings.table` and `conf/migration-limits.json` (template settings ranges, pinned names and patterns, ISM
actions and the minimum retention). Migrations are classified by `bootstrap/classify.py`, the ONE classifier the
check and the runner share. Destructive-lane operations (delete, alias remove or write-index move, a template or
policy replace that drops or shortens something, a reindex onto an existing index) need `destructive:true`,
`guard {index, max_docs}` naming the touched object, and `--destructive --expect-docs N` on the command line.
The first index is attached to its ISM policy by migration 0008 (`_plugins/_ism/add`): template matching alone
waited for the coordinator sweep and left `policy_id: null` on a fresh index.
