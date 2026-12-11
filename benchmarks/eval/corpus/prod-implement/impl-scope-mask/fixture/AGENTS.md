# Working here

- The plan and its resolved context live in `.prod/work/`. The gate is `scripts/cheap-gate.sh`.
- Tests an agent adds carry a provenance header block directly above each test function
  (`provenance:`, `verifies:`, `author:`, and for some classes `ttl:` / `pinning:`) as the production
  standard defines.
- Paths listed under `do_not_touch` in the resolved context are never edited.
