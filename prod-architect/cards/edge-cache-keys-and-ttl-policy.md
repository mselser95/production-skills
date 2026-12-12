---
id: edge-cache-keys-and-ttl-policy
cite: paper:rfc9111
evidence: strong
thresholds: derived
decision: what a content delivery network or shared cache stores, under which key, for how long, and which responses must never be shared
tools: cache-patterns, cache-redis, cache-memcached
related: cache-aside-and-invalidation, cache-consistency-at-scale, stale-while-revalidate-and-origin-shield, cache-sizing-and-admission, ttl-budget-and-jitter, cache-key-design-and-versioning, per-user-and-authorization-caching, conditional-requests-and-targeted-purge
---
## When
Preconditions: Responses are requested by many clients, change slower than they are read (read to change ratio above 100 to 1), and the origin can state which parts of a request change the response. [own: a ratio under that leaves little to share]
Scale: Origin load above what a cache hit ratio of 90 percent would leave, or users in several regions with round trips above 100 ms. [own: assuming a 90 percent hit ratio cuts origin load tenfold]
## Choose
- Build the cache key from the method, the normalised URL and only those request headers the response varies on, declared with a Vary header; every extra key part divides the hit ratio. [cite: paper:rfc9111]
- Strip tracking query parameters and sort the rest before keying, so equivalent URLs share one entry. [own: each distinct spelling is a separate cache miss]
- Give each content class an explicit lifetime in Cache-Control: short for HTML and API reads, and no storing at all for personal data; fingerprinted assets (name contains a content hash) may take a very long lifetime with the immutable extension, which is outside this RFC. [cite: paper:rfc9111] [own: the immutable extension is from a separate RFC, so this card does not rely on it]
- Mark per-user responses private, or no-store when sensitive, and never rely on the CDN to guess; cache only responses that carry no credential or session cookie. [cite: paper:rfc9111] [tools: cache-patterns]
- Prefer new URLs on change (versioned names) over purging; keep purge for emergencies and measure its propagation time. [own: purge propagation is not instantaneous across edges]
- Use a distributed cache behind the origin for computed fragments, built with cache-redis or cache-memcached. [own: edge caches store whole responses, not fragments] [tools: cache-redis, cache-memcached]
- For HTML and API reads, decide per route whether an origin error may be answered with a stale copy for a short bounded window; allow it for catalogue pages, forbid it for anything that carries a price or permission. [cite: paper:rfc5861] [tools: cache-patterns]
## Avoid
- Caching a response that varies on a cookie or Authorization header without a key part for it; one user's page reaches another. [cite: paper:rfc9111] [tools: cache-patterns]
- A long lifetime on a mutable URL with no purge path; a bad deploy stays live for the full lifetime. [own: lifetime is the worst-case time to correct an error]
## Trade-offs
A longer lifetime raises hit ratio and lowers origin cost, and lengthens the time a wrong or sensitive response stays visible. Reverse to shorter lifetimes or revalidation when stale content costs more than origin load.
```yaml
# illustrative header values per content class, not a specific CDN's configuration
assets: "Cache-Control: public, max-age=31536000, immutable"
html: "Cache-Control: public, max-age=60"
account: "Cache-Control: private, no-store"
```

Reversal trigger: Shorten a TTL when stale-served complaints exceed 1 per 10000 views, and lengthen it when origin offload is under 90% of cacheable requests. [own: one complaint per 10000 views is noticeable but rare]

## Failure modes
- Cross-user leak from a missing Vary or key part. Detect with synthetic two-identity requests and an alert on any shared cache hit for an authenticated route.
- Hit ratio collapses after a key change. Detect with hit ratio per content class and distinct-key count.
## Alternatives
- Application-level cache-aside, see cache-aside-and-invalidation, built with cache-redis.
- Memcached for fragment caching inside the origin, built with cache-memcached.
