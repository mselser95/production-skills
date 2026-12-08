"""http_cache_lint.py -- finds CONTRADICTIONS between what a service says a route is for and the cache headers the route emits.

Two declarative files, both JSON, both `schema` 1:
  routes   {"schema": 1, "routes": [{"route": "/account", "audience": "public|per-user|never", "max_age": 60, "validators": true,
                                     "varies_on": ["accept-language"]}]}
           audience   public: the same body for everyone (a shared cache may keep it); per-user: depends on who asks; never: must not be cached
           max_age    the intended lifetime in seconds (required for public and per-user, absent or 0 for never)
           validators true when the route is meant to be revalidated with an ETag or Last-Modified
           varies_on  request headers (lower case) the body depends on; optional
  samples  {"schema": 1, "responses": [{"route": "/account", "headers": {"cache-control": "private, max-age=60", "etag": "\\"x\\""}}]}
           the response headers the route emits (a recorded sample, or what a test harness captured); several samples per route are allowed
Rules (each finding names the rule and the fix):
  PER-USER-SHARED       per-user content whose headers carry neither `private` nor `no-store`: a shared cache may keep it
  PERSONALISED-DIRECTIVE per-user content with `public` or `s-maxage`: those directives invite a shared cache to store it, even next to `private`
  SET-COOKIE-CACHEABLE  a response that sets a cookie and carries neither `private` nor `no-store`
  MISSING-VARY          the route declares `varies_on` a header, the response is shared-cacheable and its Vary does not name that header
  VARY-ON-PUBLIC        a public route that varies on Cookie or Authorization (a copy per visitor) or on `*` (never a hit)
  NO-STORE-VALIDATORS   `no-store` on a route DECLARED with validators: they can never be used. A validator the framework adds next to `no-store` without the route
                        declaring validators is only a NOTE (harmless, and the route did not ask for it)
  NEVER-CACHEABLE       a never-cache route without `no-store`, or with a freshness directive (max-age above 0, s-maxage, public, Expires)
  LIFETIME-MISMATCH     the lifetime the headers give (s-maxage, else max-age; for per-user max-age) differs from the route's intended max_age
  VALIDATORS-MISSING    the route is meant to be revalidated and the response has neither ETag nor Last-Modified
  UNDECLARED-ROUTE      a sample for a route the routes file does not declare
  NO-SAMPLE             a declared route with no sample: its headers were never checked
  TARGETED-CACHE-CONTROL a per-user or never-cache route whose `CDN-Cache-Control` or `Surrogate-Control` makes it cacheable (max-age or s-maxage above 0
                        without `private` / `no-store` IN THAT HEADER): a CDN that implements targeted cache control obeys it instead of `Cache-Control`
NOTEs are printed, never counted: any route carrying `CDN-Cache-Control` or `Surrogate-Control` (targeted cache control is outside this lint: a CDN may follow it instead of Cache-Control), `s-maxage` next to `stale-while-revalidate` / `stale-if-error` (a specification-following shared cache gives the
stale window no effect on such a response; see contracts/http.md rule 10), and a validator next to `no-store` on a route that did not declare validators.
Input hygiene: a duplicate JSON key (also two header names that differ only in case) is INVALID, never "the last one wins"; a header value may be a
string or a LIST of strings (joined with ", "); header and directive names are case-insensitive. A field-qualified `private="x"` or `no-cache="x"` is NOT
the plain directive: a shared cache may still store the rest of the response, so it does not protect a per-user route.
usage: http_cache_lint.py --routes FILE --samples FILE      Final line `http-cache-lint: FINDINGS <N>`. Exit 0 none, 1 findings, 2 invalid input.
"""
import json
import sys

sys.dont_write_bytecode = True
AUDIENCES = ("public", "per-user", "never")
ROUTE_KEYS, SAMPLE_KEYS = {"route", "audience", "max_age", "validators", "varies_on"}, {"route", "headers"}


def parse_cc(value):
    out = {}
    for part in str(value or "").split(","):
        name, sep, arg = part.strip().partition("=")
        if name.strip():
            out[name.strip().lower()] = arg.strip().strip('"') if sep else None
    return out


def plain(cc, name):
    """True when the directive is present WITHOUT a field list: `private` yes, `private="set-cookie"` no."""
    return name in cc and cc[name] is None


def _no_duplicates(pairs):
    seen = {}
    for k, v in pairs:
        if k in seen:
            raise ValueError("duplicate JSON key %r" % k)
        seen[k] = v
    return seen


def loads(text):
    """json.loads that refuses a duplicate key, so a later value cannot silently hide an earlier one."""
    return json.loads(text, object_pairs_hook=_no_duplicates)


def norm_headers(hdrs):
    """{lower-case name: one string}. A list value is joined with ', '. Two names that differ only in case, or a value that is neither a string nor a list of strings, raise ValueError."""
    out = {}
    for k, v in hdrs.items():
        name = str(k).lower()
        if name in out:
            raise ValueError("header %r is given twice (names are case-insensitive)" % name)
        if isinstance(v, list) and all(isinstance(x, str) for x in v):
            v = ", ".join(v)
        if not isinstance(v, str):
            raise ValueError("header %r must be a string or a list of strings" % name)
        out[name] = v
    return out


def seconds(cc, name):
    arg = cc.get(name)
    return int(arg) if isinstance(arg, str) and arg.isdigit() else 0


def vary_names(headers):
    return {n.strip().lower() for n in str(headers.get("vary", "")).split(",") if n.strip()}


def validate(routes, samples):
    errs = []
    if not isinstance(routes, dict) or set(routes) != {"schema", "routes"} or routes.get("schema") != 1 or not isinstance(routes["routes"], list):
        return ["routes file must be {schema: 1, routes: [...]}"]
    if not isinstance(samples, dict) or set(samples) != {"schema", "responses"} or samples.get("schema") != 1 or not isinstance(samples["responses"], list):
        return ["samples file must be {schema: 1, responses: [...]}"]
    seen = set()
    for r in routes["routes"]:
        if not isinstance(r, dict) or set(r) - ROUTE_KEYS or not isinstance(r.get("route"), str) or r.get("audience") not in AUDIENCES:
            errs.append("a route needs {route, audience: %s} and only the keys %s: %r" % ("|".join(AUDIENCES), sorted(ROUTE_KEYS), r))
            continue
        if r["route"] in seen:
            errs.append("route %s is declared twice" % r["route"])
        seen.add(r["route"])
        if r["audience"] != "never" and not isinstance(r.get("max_age"), int):
            errs.append("route %s: a %s route needs an integer max_age" % (r["route"], r["audience"]))
        if r["audience"] == "never" and r.get("max_age", 0) != 0:
            errs.append("route %s: a never-cache route cannot have a max_age" % r["route"])
        if "validators" in r and not isinstance(r["validators"], bool):
            errs.append("route %s: validators must be true or false" % r["route"])
        if not all(isinstance(h, str) and h == h.lower() for h in r.get("varies_on", [])):
            errs.append("route %s: varies_on is a list of lower-case header names" % r["route"])
    for s in samples["responses"]:
        if not isinstance(s, dict) or set(s) != SAMPLE_KEYS or not isinstance(s["route"], str) or not isinstance(s["headers"], dict):
            errs.append("a sample needs exactly {route, headers}: %r" % s)
            continue
        try:
            norm_headers(s["headers"])
        except ValueError as e:
            errs.append("sample for %s: %s" % (s["route"], e))
    return errs


def lint_one(route, hdrs):
    """-> ([(rule, message, fix)], [note]) for one sample of one route."""
    out, notes = [], []
    h = norm_headers(hdrs)
    cc = parse_cc(h.get("cache-control"))
    aud = route["audience"]
    protected = plain(cc, "private") or "no-store" in cc
    validators = "etag" in h or "last-modified" in h
    lifetime = seconds(cc, "s-maxage") if "s-maxage" in cc else seconds(cc, "max-age")
    if aud == "per-user" and not protected:
        out.append(("PER-USER-SHARED", "per-user content with no `private` and no `no-store`: a shared cache may store it and serve it to another user",
                    "add `private` (or `no-store` when the body is sensitive)"))
    if aud == "per-user" and ("public" in cc or "s-maxage" in cc):
        out.append(("PERSONALISED-DIRECTIVE", "per-user content carries `%s`, which invites a shared cache to store it" % ("public" if "public" in cc else "s-maxage"),
                    "remove `public` and `s-maxage` from this route; keep `private, max-age=N`"))
    if "set-cookie" in h and not protected:
        out.append(("SET-COOKIE-CACHEABLE", "the response sets a cookie and is not private or no-store: a cache that stores it replays the cookie to the next visitor",
                    "move the cookie to a response that is `private` or `no-store`, or stop setting it on this route"))
    if not protected:
        for need in route.get("varies_on", []):
            if need not in vary_names(h) and "*" not in vary_names(h):
                out.append(("MISSING-VARY", "the body depends on request header %s and the shared-cacheable response does not name it in Vary" % need,
                            "add `Vary: %s` (the secondary cache key), or stop depending on the header" % need))
    if aud == "public" and (vary_names(h) & {"cookie", "authorization", "*"}):
        bad = sorted(vary_names(h) & {"cookie", "authorization", "*"})
        out.append(("VARY-ON-PUBLIC", "a public route varies on %s: one copy per visitor, or never a hit (`*`)" % ", ".join(bad),
                    "vary only on headers that change the body for everyone (Accept-Encoding, Accept-Language), or declare the route per-user"))
    for tname in ("cdn-cache-control", "surrogate-control"):
        if tname in h:
            notes.append("targeted cache control is outside this lint: a CDN may follow %s instead of Cache-Control" % tname)
            tcc = parse_cc(h[tname])
            if aud in ("per-user", "never") and not (plain(tcc, "private") or "no-store" in tcc) and (seconds(tcc, "max-age") > 0 or seconds(tcc, "s-maxage") > 0):
                out.append(("TARGETED-CACHE-CONTROL", "a %s route carries %s: %s, which a CDN that implements targeted cache control obeys over Cache-Control" % (aud, tname, h[tname]),
                            "remove the header, or make it `no-store` / `private` like Cache-Control"))
    if "no-store" in cc and route.get("validators"):
        out.append(("NO-STORE-VALIDATORS", "`no-store` on a route declared with validators: nothing is kept, so the ETag / Last-Modified can never be used",
                    "declare validators: false, or replace `no-store` with `private, no-cache` if revalidation is the intent"))
    elif "no-store" in cc and validators:
        notes.append("a validator next to `no-store` is never used (the route did not declare validators, so this is only a note)")
    if aud == "never":
        fresh = seconds(cc, "max-age") > 0 or "s-maxage" in cc or "public" in cc or "expires" in h
        if "no-store" not in cc or fresh:
            out.append(("NEVER-CACHEABLE", "a never-cache route %s" % ("has a freshness directive (max-age above 0, s-maxage, public or Expires)" if fresh else "does not say `no-store`"),
                        "emit exactly `Cache-Control: no-store` and no freshness header"))
    if aud != "never" and "no-store" not in cc and route.get("max_age") is not None:
        got = lifetime if aud == "public" else seconds(cc, "max-age")
        if got != route["max_age"]:
            out.append(("LIFETIME-MISMATCH", "the headers give a lifetime of %d s, the route intends %d s" % (got, route["max_age"]),
                        "set %s=%d" % ("s-maxage (or max-age)" if aud == "public" else "max-age", route["max_age"])))
    if route.get("validators") and aud != "never" and not validators:
        out.append(("VALIDATORS-MISSING", "the route is meant to be revalidated and the response has neither ETag nor Last-Modified",
                    "emit a validator derived from a row version, or declare validators: false"))
    return out, notes


def lint(routes, samples):
    """-> (findings, notes). findings: [(route, rule, message, fix)]."""
    by = {r["route"]: r for r in routes["routes"]}
    findings, notes, seen = [], [], set()
    for s in samples["responses"]:
        r = by.get(s["route"])
        if r is None:
            findings.append((s["route"], "UNDECLARED-ROUTE", "a sample for a route the routes file does not declare", "declare the route with its audience"))
            continue
        seen.add(s["route"])
        f, n = lint_one(r, s["headers"])
        findings += [(s["route"],) + x for x in f]
        notes += [(s["route"], x) for x in n]
        cc = parse_cc(norm_headers(s["headers"]).get("cache-control"))
        if "s-maxage" in cc and ("stale-while-revalidate" in cc or "stale-if-error" in cc):
            notes.append((s["route"], "s-maxage next to a stale window: a specification-following shared cache gives the window no effect on this response; only a CDN documented to honour it will (contracts/http.md rule 10)"))
    for route in sorted(set(by) - seen):
        findings.append((route, "NO-SAMPLE", "a declared route with no sample: its headers were never checked", "add a recorded response for the route"))
    return findings, notes


def main(argv):
    args = {}
    i = 0
    while i < len(argv):
        if argv[i] in ("--routes", "--samples") and i + 1 < len(argv):
            args[argv[i][2:]] = argv[i + 1]
            i += 2
        else:
            print("http-cache-lint: usage: --routes FILE --samples FILE")
            return 2
    if set(args) != {"routes", "samples"}:
        print("http-cache-lint: usage: --routes FILE --samples FILE")
        return 2
    try:
        docs = []
        for k in ("routes", "samples"):
            with open(args[k], encoding="utf-8") as f:
                docs.append(loads(f.read()))
    except (OSError, ValueError) as e:
        print("INVALID cannot read the input: %s" % e)
        print("http-cache-lint: INVALID 1")
        return 2
    errs = validate(*docs)
    if errs:
        for e in errs:
            print("INVALID " + e)
        print("http-cache-lint: INVALID %d" % len(errs))
        return 2
    findings, notes = lint(*docs)
    for route, rule, msg, fix in findings:
        print("FINDING %s %s: %s -- fix: %s" % (route, rule, msg, fix))
    for route, msg in notes:
        print("NOTE %s: %s" % (route, msg))
    print("http-cache-lint: FINDINGS %d" % len(findings))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
