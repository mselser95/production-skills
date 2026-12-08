# TTL with jitter

Every TTL is the base TTL spread randomly around it, so entries filled together do not expire together.

Reference subject: `ttl_jitter`. Vectors: `patterns/vectors/ttl_jitter.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [tj.a] ttl = base * (1 + frac * (2u - 1)) for u drawn from the CLOSED range [0, 1]: a symmetric band of +-frac around the base, both edges reachable. The range is closed on purpose: the random source is injected, and the generators a caller may inject include ones that can return exactly 1 (an integer scaled by its maximum, a scripted test value); the reference cannot make a half-open promise on the caller's behalf, and the bound below holds at u = 1 too. Typical language generators return [0, 1), which is a subset and changes nothing. A value outside [0, 1] would leave the band, so the runner refuses to run a vector whose script has one; the reference itself does not clamp.
2. [tj.b] frac is within [0.1, 0.2], the range the cache-architect decision card states. The reference refuses a configuration outside it: 0 is the synchronised expiry the pattern prevents, more makes the staleness bound too loose to state.
3. [tj.c] The jitter applies to every fill, on the read path as well as in bulk loads.
4. [tj.d] The random source is injected and must stay within [0, 1] (rule 1). Tests script it (a list, or an even sweep); a production implementation uses its language's generator.

## Failure modes

- Jitter removed: a batch filled at one moment expires at one moment and the origin takes the whole batch.
- One-sided jitter: the TTLs never fall below the base, which looks random and still synchronises the upper half.

## Bound

Staleness is at most base*(1+frac).

## Vectors

- `ttl_jitter.ttl-stays-inside-the-band`: every assigned TTL lies within base*(1-frac) .. base*(1+frac)
- `ttl_jitter.ttl-spreads-over-the-band`: 100 fills with an even random source cover the band and take many distinct TTLs
- `ttl_jitter.entries-written-together-do-not-expire-together`: at the base TTL about half the entries are gone, not all of them
- `ttl_jitter.everything-is-gone-after-the-band`: after base*(1+frac) every entry has expired
- `ttl_jitter.read-path-fill-uses-jitter`: a fill on a miss draws its TTL from the same band (random source 0 gives the lower edge)
- `ttl_jitter.no-jitter-config-is-refused`: a jitter fraction of 0 is refused: it is the thundering expiry the pattern exists to prevent
- `ttl_jitter.jitter-above-the-band-is-refused`: a jitter fraction above 0.2 is refused: it makes the staleness bound too loose to state
- `ttl_jitter.upper-edge-reaches-the-top`: a random draw of 1 gives exactly base*(1+frac): the band is closed at the top
- `ttl_jitter.the-injected-source-decides-each-ttl`: each fill takes its TTL from the next value of the injected source and nothing else: draws of 0.25 and 0.75 give 92.5 % and 107.5 % of the base
- `ttl_jitter.the-lower-fraction-edge-is-accepted`: a fraction of exactly 0.1 is accepted (the band is inclusive at the low end)
- `ttl_jitter.the-upper-fraction-edge-is-accepted`: a fraction of exactly 0.2 is accepted (the band is inclusive at the high end)
