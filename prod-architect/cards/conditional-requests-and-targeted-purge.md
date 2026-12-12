---
id: conditional-requests-and-targeted-purge
cite: paper:rfc9111
evidence: moderate
thresholds: derived
decision: whether an API response is kept fresh by revalidation with validators, by short lifetimes, or by tagged purge, given how often it changes and how big it is
tools: cache-patterns
related: edge-cache-keys-and-ttl-policy, stale-while-revalidate-and-origin-shield
alternatives: none
---
## When
Preconditions: An HTTP API response is cacheable by a browser or CDN, it changes on writes at a rate you know, and you can compute a validator (version number, row hash) cheaper than building the body. [own: a validator that costs as much as the body saves nothing]
Scale: Revalidation pays above 10 KB bodies or when building the response costs over 20 ms, and purging pays when more than 1000 cached URLs depend on one changing object. [own: both are assumed thresholds, the fan-out is what makes URL-by-URL purge impractical]
## Choose
- Send a validator (an entity tag or last-modified time) on every cacheable response, so an expired entry is checked with a conditional request and answered with a no-body not-modified status that refreshes the stored copy. [cite: paper:rfc9111] [tools: cache-patterns]
- Make the validator cheap: derive it from a row version or update counter, never from the rendered body, so the 304 path skips the work that made the body slow. [own: hashing the body needs the body]
- Use revalidation (short max-age plus validators) where changes are frequent but bodies are large: at 50 KB bodies and 90 percent unchanged, revalidation saves about 45 KB per request on average. [own: 50 KB x 0.9 = 45 KB]
- Use tagged purge (a tag per object on each response, one purge call per change) where one change touches many URLs and the lifetime is long; measure propagation time to all edges and keep it under the staleness budget. [own: a purge is not instant across edges]
- Prefer versioned names for immutable assets, which never need a purge, and treat tagged purge as the exception for mutable URLs that cannot be versioned, so purge volume stays low. [own: every purge call is an extra failure path to monitor]
## Avoid
- A weak validator on a representation that changes bytes without changing meaning, when range requests or byte-exact caches rely on it. [own: a weak tag cannot support byte-range reuse]
- Purging by URL pattern scans on the hot path of a deploy, which slows both origin and purge API. [own: scans scale with the number of cached URLs]
- Revalidation for tiny bodies under 1 KB, where the round trip costs more than the body. [own: the 304 still pays the full request latency]
## Trade-offs
Revalidation always asks the origin (cheap but not free); long lifetimes with purge ask it never but depend on purge reliability. Reverse to a short lifetime when purge delivery is not provably complete within the budget.

Reversal trigger: Move to short lifetimes when purge delivery is not complete within 5 s at p99 of the freshness budget, or revalidation hits exceed 50% of origin load. [own: 5 s is the time a user waits before refreshing by hand]

## Failure modes
- A purge is lost at one edge: detect with a synthetic request per edge after each purge comparing the version header.
- The validator changes on every request: detect with a 304 ratio near zero on routes meant to revalidate.
- Tags drift from objects: detect with a share of purges that match zero cached URLs.
## Alternatives
- Alternatives are none in tree because the tree ships no CDN module; the edge-cache-keys-and-ttl-policy card holds the key and lifetime rules this card builds on.
