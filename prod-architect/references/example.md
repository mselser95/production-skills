# Worked example: invoicing SaaS, 200 tenants

No cards exist: the ADR opens with the line "NO CARD COVERAGE" and every decision is `[own]`.

## Inputs (ADR section 2, abridged)
| Row | Value | Source |
|-----|-------|--------|
| Request rate | 50 req/s PEAK | human |
| Read/write | 20 reads per write | human |
| Payload / volume | 4 KB invoice; 3M invoices/month (average), 7 years | human |
| Durability | loss at most 5 min | human |
| Tenancy | 200 tenants, isolation required | human |
| Headroom | 2x on the peak, once | [own: default headroom 2x, no intake answer] |

Math (capacity-math): writes 50/21 = 2.4/s peak, x2 = 5/s. Storage = 3M x 4 KB x 84 months x 2 copies x 1.5 index = 3.0 TB at year 7. Class OLTP store `[own]`: 5k writes/s and 5 TB per node: 5/s and 3.0 TB fit ONE node. Not a reason to leave the default; trigger below. To measure before commit: the OLTP per-node figures (5 TB, 5k writes/s), owner billing lead.

## One decision block (Decisions)
```
Concern: data model and storage engine
Options: A one relational DB | B document store | C DB per tenant
Card: [own: transactions over invoice and ledger lines; 5 writes/s far under one node]; card missing: relational capacity of one primary
Rule applied: stay on one database while writes and data fit one node
Numbers: 5 writes/s vs 5k/s [own]; 3.0 TB at year 7 vs 5 TB [own]
Decision: A   Reversal cost: high (human confirmed)
Reversal trigger: writes above 1k/s for 1 h, or data above 4 TB (80% of budget)
Tool: db-postgres
```
Second trigger (replication): standby lag over 60 s for 5 min puts the 5-min loss budget at risk: go synchronous.

## ADR headings
Status; Inputs; Decisions; Selected modules; Not selected; Gaps; Human checkpoints; Assumptions to confirm; Hand-off (outputs.md).

## selection.json
```json
{"schema_version": 1, "service": "invoicing", "layout": "single", "adr": "docs/design/adr-invoicing.md",
 "slots": {"OWNER": "billing"},
 "modules": [
  {"id": "service-go", "reason": "one deployable", "own": "no card covers service shape; team knows the language"},
  {"id": "db-postgres", "reason": "one relational database", "own": "no card yet; see the decision block above"}],
 "rejected": [{"id": "cache-redis", "reason": "no read number needs it"}, {"id": "broker-kafka", "reason": "no stream workload"}]}
```
Validate: `python3 -I -B scripts/selection-to-assemble.py --selection docs/design/selection.json --dest /tmp/x --cards-dir prod-architect/cards` (exit 0, argv on stdout; 2 fix the selection, 3 report a tool bug).

## Gaps (paste-ready) and risks
- `card missing: multi-tenant isolation`; `card missing: relational capacity of one primary` (the `card missing:` line is the fallback form allowed by outputs.md until the ledger file exists).

| Risk | Failure mode | Detection signal | Decision | Mitigation |
|------|--------------|------------------|----------|------------|
| Cross-tenant read | a query without the tenant filter leaks invoices | alert on any query with no tenant predicate; test over every table | tenancy | enforced filter |
| Standby lag | loss above 5 min on failover | replication lag over 60 s for 5 min | replication | go synchronous |
