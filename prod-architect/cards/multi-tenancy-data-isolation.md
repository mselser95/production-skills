---
id: multi-tenancy-data-isolation
cite: paper:multi-tenant-databases-saas
evidence: moderate
thresholds: derived
decision: how tenants of one product share a database: shared tables with a tenant column, a schema per tenant, or a database per tenant
tools: db-postgres
related: online-schema-change, partitioning-and-rebalancing, authorization-model-choice, audit-trail-privacy-and-erasure, identity-aware-access-for-internal-services, personal-data-collection-and-retention-limits, cell-based-blast-radius, per-tenant-capacity-and-admission, workload-isolation-boundary
---
## When
Preconditions: One product serves many customers, each customer's rows must never be visible to another, and you can state per-tenant needs (restore a single tenant, contractual data location, size of the largest tenant versus the median). [own: those three facts decide the layout]
Scale: Shared tables suit thousands of small tenants; a schema or database per tenant suits at most a few hundred, because per-tenant catalog objects and migrations multiply by the tenant count. [own: planning heuristic, the limit depends on migration tooling] Numeric bar: 1000 or more small tenants for shared tables, under 500 for schema per tenant. [own: catalog objects per tenant grow until a few hundred tenants]
## Choose
- Enforce a tenant's throughput limit on its total through shared token buckets rather than an even split per partition, which throttles skewed tenants who are under their limit. [cite: paper:dynamodb-predictable-performance]
- Start with shared tables and a non-null tenant id column on every tenant-owned table when tenants are many and similar in size; this gives the lowest cost per tenant and one migration for all. [cite: paper:multi-tenant-databases-saas] [tools: db-postgres]
- Lead every primary key, unique constraint and index with the tenant id, and carry it in every foreign key, so a join can never cross tenants and the planner can prune to one tenant's range. [own: key order makes tenant scoping physical, not only logical] [tools: db-postgres]
- Add row-level security as a second guard: the application sets the tenant per transaction and the policy filters on it, so a forgotten WHERE clause returns only the current tenant's rows instead of every tenant's. [own: defence in depth, the application filter stays the primary path] [tools: db-postgres]
- Connect as a role that is neither the table owner nor a superuser nor holds BYPASSRLS: superusers and BYPASSRLS roles always skip row-level security, and the owner skips it unless the table is forced, which binds the owner only. The module's application role is already a non-owner. [own: documented database behaviour, a common silent hole] [tools: db-postgres]
- Give a tenant its own schema or database when it needs a separate restore, a separate encryption key, a data location of its own, or is large enough to disturb the rest; backup and migration time also grow with tenant count. [own: operational properties of the layouts, not argued by the cited paper]
- Make the tenant id come from the authenticated session, never from a request field the caller controls, and deny by default when it is unset. [cite: paper:protection-information-computer-systems]
```sql
CREATE TABLE invoice (
  tenant_id uuid NOT NULL,
  id        uuid NOT NULL,
  PRIMARY KEY (tenant_id, id)
);
ALTER TABLE invoice ENABLE ROW LEVEL SECURITY;
ALTER TABLE invoice FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON invoice
  USING (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);
-- per transaction; the true flag scopes it like SET LOCAL
SELECT set_config('app.tenant_id', '0b6c0d0e-0000-4000-8000-000000000001', true);
```
## Avoid
- A tenant column that is nullable or absent on some child tables; that table becomes the leak. [own: one unscoped table defeats every other guard]
- Relying on row-level security alone with a pooled connection that keeps the tenant setting between requests; set it per transaction (SET LOCAL semantics), which a transaction-mode pooler requires. [own: session-level settings survive pool reuse and cross tenants]
- A schema per tenant for tens of thousands of tenants, where the per-table metadata cost of so many tables becomes the limit. [cite: paper:multi-tenant-databases-saas]
- Unique ids that are global when tenants can import their own ids; scope uniqueness to the tenant. [own: collisions between tenants should not be an error]
## Trade-offs
Shared tables are cheapest and simplest to migrate, but one tenant's heavy query is a noisy neighbour for all, and restoring one tenant means extracting rows, not restoring a file. Per-tenant databases isolate load and restore cleanly, but cost more per tenant and turn every migration into a fleet rollout that can end half-applied. Reverse when one tenant's load or contract needs break the shared layout: move that tenant to its own schema or database and keep the rest shared. [own: hybrid placement follows the largest or strictest tenants]

Reversal trigger: Move a tenant to its own database when it exceeds 10% of shared data or contract terms require it; stop schema-per-tenant at about 500 tenants. [own: a tenth of shared data makes one tenant a noisy neighbour]

## Failure modes
- A query or job runs without tenant scope and reads or writes across tenants. Detect with a test that runs every query as tenant A and asserts zero rows of tenant B, and with a count of statements executed with the tenant setting unset.
- A role owns tables and silently bypasses the policy. Detect with a check on role attributes and on the forced flag in the catalog, run in CI.
- A noisy tenant starves others. Detect with per-tenant query time and rows scanned, sliced by tenant id.
- A fleet migration stops partway across tenant schemas. Detect with a per-tenant schema version table and an alert on any tenant behind the target.
## Alternatives
- Shared tables with the guard above, built with db-postgres: wins for many small tenants. [tools: db-postgres]
- Document store with a tenant key in every document and collection, built with db-mongo: wins when tenants have varied record shapes. [tools: db-mongo]
- Authorization checks that sit above the data layout: see authorization-model-choice; none in tree as a module.
