---
id: authorization-model-choice
cite: paper:zanzibar
evidence: moderate
thresholds: derived
decision: which authorization model to use (roles, attributes or relationships), where checks run, and how fresh a permission decision must be
tools: db-postgres
related: multi-tenancy-data-isolation, cache-aside-and-invalidation, end-to-end-and-layering, graph-and-relationship-queries, identity-aware-access-for-internal-services, per-user-and-authorization-caching, api-gateway-vs-service-mesh
---
## When
Preconditions: More than one service or screen must answer the question "may this subject do this action on this object", and you can say how stale an answer may be after a grant or a revocation (a staleness budget in seconds). [own: the budget decides caching and where checks live]
Scale: Roles stay manageable below roughly a dozen distinct roles; once permissions depend on the object (sharing, ownership, folders), roles multiply and a relationship model pays off. [own: planning heuristic, not a measured limit] Numeric bar: about 12 roles, or object-dependent permissions in over 30% of checks. [own: roles beyond a dozen exceed what a reviewer can audit at a glance]
## Choose
- Use role-based checks when permissions depend only on what kind of user someone is and the role list is short and stable. [own: simplest model that is auditable]
- Use relationship-based checks (stored subject, relation, object tuples, with inheritance through parents and groups) when access follows sharing, ownership or hierarchy. [cite: paper:zanzibar]
- Add attribute conditions (time, device state, tenant plan) as extra predicates on top of a role or relation, not as the whole model, so decisions stay explainable. [own: attributes alone are hard to audit]
- Check on every access path, at the service that owns the data, and default to deny when the answer is missing or the checker is unreachable. [cite: paper:protection-information-computer-systems]
- Decide on identity and device context of the request, never on the network location the request came from. [cite: paper:beyondcorp]
- When a revocation must not be seen late, evaluate against data at least as new as the change, carrying a consistency token that is stored with the content version when it is written and sent with the check, and cache only inside that guarantee. [cite: paper:zanzibar]
- Grant the least privilege that does the job, and give service identities scoped permissions of their own instead of one shared super-credential. [cite: paper:protection-information-computer-systems]
```sql
CREATE TABLE relation_tuple (
  object_type text NOT NULL,
  object_id   text NOT NULL,
  relation    text NOT NULL,
  subject_type text NOT NULL,
  subject_id  text NOT NULL,
  subject_relation text NOT NULL DEFAULT '',
  PRIMARY KEY (object_type, object_id, relation, subject_type, subject_id, subject_relation)
);
CREATE INDEX relation_tuple_by_subject
  ON relation_tuple (subject_type, subject_id, subject_relation);
```
## Avoid
- Treating "inside the private network" or "behind the gateway" as proof of identity or permission. [cite: paper:beyondcorp]
- Checking only at the edge and trusting every internal caller; one internal route without a check bypasses it. [cite: paper:protection-information-computer-systems]
- Caching an allow decision past the staleness budget, which lets a removed user keep access. [own: plain staleness of a cached answer]
- Evaluating a check against an access list older than the content: if a user is removed and content is added afterwards, a check at the stale list shows the removed user the new content (the new-enemy problem). [cite: paper:zanzibar]
- Role names baked into code as string comparisons in many services; changes then need a release of each. [own: scattering makes audits and changes expensive]
## Trade-offs
A central authorization service gives one audit point and one model, but adds a network hop to every request, becomes critical infrastructure, and needs its own consistency story. Local library checks over locally held data are fast and survive outages, but the model drifts between services. Reverse when checks in each service start to disagree, or when sharing semantics appear in a third service: centralise the model and keep data-local caches within the budget. [own: disagreement between services is the trigger]

Reversal trigger: Move from roles to relationship checks when roles pass about 12 or when over 30% of permission questions depend on the object; move checks local if the central service adds over 10 ms at p99. [own: a dozen roles is the most a reviewer can hold in mind]

## Failure modes
- Revoked access still works. Detect with a synthetic test that revokes a grant and polls until denied, alerting when the time exceeds the staleness budget.
- The checker is down and callers fail open. Detect with a count of allow decisions made on error paths, which must be zero.
- Tuple growth and deep inheritance slow checks. Detect with check latency percentiles and graph depth per check.
- A route with no check at all. Detect with a route inventory test that fails on a handler lacking a recorded authorization call.
## Alternatives
- Tuples held in a relational table, built with db-postgres: wins at modest size when permission changes must commit with business data. [tools: db-postgres]
- A dedicated authorization service or policy engine: none in tree; follow SCHEMA.md, no module exists, and the choice stays a design decision until one ships.
- Tenant-level data isolation, see multi-tenancy-data-isolation, covers rows not actions and does not replace this card; none in tree as a module.
