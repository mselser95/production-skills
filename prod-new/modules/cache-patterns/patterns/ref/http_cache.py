"""http_cache.py -- a SHARED cache (reverse proxy or CDN) in front of one origin, as a pure function of a request, the stored state, an
injected clock and a scripted origin. Contract: ../contracts/http.md. Vectors: ../vectors/http.json (schema in ../vectors/SCHEMA.md).

Everything is hermetic: time is an integer number of SECONDS that only a `tick` step moves; "dates" (Date, Expires, Last-Modified) are
integers on that same clock, not HTTP-date text; the origin is a table of scripted resources. No sockets, no wall clock.
A request is {method, url, headers}; header names are lower case. A cache response is
{status, headers, body, source, age}: `source` says how it was produced (hit, miss, revalidated, stale-while-revalidate,
stale-if-error, gateway-timeout, only-if-cached, origin-error, pass-through) and `age` is the Age the cache reports (None when the
body came straight from the origin).
"""
from .core import Clock, ConfigError, SchemaError

UNSAFE = ("POST", "PUT", "DELETE", "PATCH")
CONFIG_KEYS = ("strict_s_maxage", "set_cookie")


class OriginDown(Exception):
    """A connection failure to the origin (distinct from the origin answering with a 5xx)."""


def parse_cc(value):
    """Cache-Control (or any comma list of `name[=arg]`) -> {lower-case name: arg or None}. Quoted strings are out of scope."""
    out = {}
    for part in (value or "").split(","):
        part = part.strip()
        if not part:
            continue
        name, sep, arg = part.partition("=")
        out[name.strip().lower()] = arg.strip().strip('"') if sep else None
    return out


def delta(cc, name):
    """A delta-seconds directive: its integer, 0 for an unparsable one (treated as already stale), None when absent."""
    if name not in cc:
        return None
    arg = cc[name]
    return int(arg) if arg is not None and arg.isdigit() else 0


def to_int(text):
    return int(text) if isinstance(text, str) and text.lstrip("-").isdigit() else None


class Origin:
    """Scripted resources: {url: {status, headers, body | body_by, unsafe_status}}. Answers conditionals (If-None-Match wins over
    If-Modified-Since). Every call is logged."""

    def __init__(self, clock, resources):
        self.clock, self.resources, self.down = clock, dict(resources), False
        self.calls, self.conditional, self.bodies_sent = 0, 0, 0

    def fetch(self, method, url, headers):
        self.calls += 1
        if "if-none-match" in headers or "if-modified-since" in headers:
            self.conditional += 1
        if self.down:
            raise OriginDown(url)
        res = self.resources.get(url)
        if method != "GET":
            return {"status": (res or {}).get("unsafe_status", 200), "headers": {}, "body": ""}
        if res is None:
            return self._answer(404, {}, "not found")
        hdrs = {k.lower(): v for k, v in res.get("headers", {}).items()}
        hdrs.setdefault("date", str(self.clock.ms))
        eby = res.get("etag_by")  # a different representation has its own strong validator
        if eby:
            hdrs["etag"] = eby["values"].get(headers.get(eby["header"]), eby.get("default", ""))
        status = res.get("status", 200)
        if status == 200:
            if "if-none-match" in headers:
                if "etag" in hdrs and headers["if-none-match"] == hdrs["etag"]:
                    return {"status": 304, "headers": hdrs, "body": ""}
            elif "if-modified-since" in headers:
                lm, ims = to_int(hdrs.get("last-modified")), to_int(headers["if-modified-since"])
                if lm is not None and ims is not None and lm <= ims:
                    return {"status": 304, "headers": hdrs, "body": ""}
        by = res.get("body_by")
        body = res.get("body", "")
        if by:
            body = by["values"].get(headers.get(by["header"]), by.get("default", ""))
        return self._answer(status, hdrs, body)

    def _answer(self, status, hdrs, body):
        self.bodies_sent += 1
        return {"status": status, "headers": hdrs, "body": body}


class HttpSharedCache:
    """The shared cache. config: strict_s_maxage (bool, the default is true: s-maxage carries proxy-revalidate, so an s-maxage response is
    never served stale, not inside a stale window either; false is an opt-in deviation for a CDN documented to honour the windows)
    and set_cookie ("never-store" is the house rule; "store" is what the RFC itself permits)."""

    def __init__(self, clock, origin, cfg):
        for k in CONFIG_KEYS:
            if k not in cfg:
                raise SchemaError("config lacks %r" % k)
        for k in cfg:
            if k not in CONFIG_KEYS:
                raise SchemaError("unknown config key %r" % k)
        if cfg["set_cookie"] not in ("never-store", "store") or not isinstance(cfg["strict_s_maxage"], bool):
            raise ConfigError("set_cookie must be never-store|store and strict_s_maxage a boolean")
        self.clock, self.origin, self.cfg = clock, origin, cfg
        self.entries = {}   # url -> [entry]
        self.pending = []   # entries whose background revalidation has not run
        self.urls = set()

    # ---- the rules that decide what may be stored
    def storable(self, req, resp):
        cc = parse_cc(resp["headers"].get("cache-control"))
        if req["method"] != "GET" or resp["status"] != 200:
            return False
        if "no-store" in cc:
            return False
        if "private" in cc:
            return False
        if "set-cookie" in resp["headers"] and self.cfg["set_cookie"] == "never-store":
            return False
        if "authorization" in req["headers"] and not self._allows_authorized(cc):
            return False
        return True

    @staticmethod
    def _allows_authorized(cc):
        return "public" in cc or "must-revalidate" in cc or "s-maxage" in cc

    def lifetime(self, headers):
        cc = parse_cc(headers.get("cache-control"))
        if delta(cc, "s-maxage") is not None:
            return delta(cc, "s-maxage")
        if delta(cc, "max-age") is not None:
            return delta(cc, "max-age")
        exp, date = to_int(headers.get("expires")), to_int(headers.get("date"))
        if exp is not None and date is not None:
            return max(0, exp - date)
        return 0  # no heuristic freshness in this contract: no explicit lifetime means stale at once

    def age(self, e):
        return e["initial_age"] + (self.clock.ms - e["stored_at"])

    def _initial_age(self, headers):
        date = to_int(headers.get("date"))
        apparent = 0 if date is None else max(0, self.clock.ms - date)
        carried = to_int(headers.get("age")) or 0
        return max(apparent, carried)

    # ---- cache key: URL, then the Vary secondary key
    @staticmethod
    def _vary_names(headers):
        return [n.strip().lower() for n in headers.get("vary", "").split(",") if n.strip()]

    def _matches(self, e, req):
        for name in e["vary"]:
            if name == "*":
                return False
            if req["headers"].get(name) != e["req_headers"].get(name):
                return False
        return True

    def _select(self, req):
        for e in self.entries.get(req["url"], []):
            if self._matches(e, req):
                return e
        return None

    def _usable_for(self, e, req):
        """9111 3.5: a response made for an Authorization request, or held for one, needs explicit permission to be reused."""
        if "authorization" in req["headers"]:
            return self._allows_authorized(parse_cc(e["headers"].get("cache-control")))
        return True

    def _store(self, req, resp, replacing=None):
        url = req["url"]
        keep = [e for e in self.entries.get(url, []) if e is not replacing]
        if resp is not None and self.storable(req, resp):
            vary = self._vary_names(resp["headers"])
            e = {"req_headers": dict(req["headers"]), "vary": vary, "status": 200, "headers": dict(resp["headers"]), "body": resp["body"],
                 "stored_at": self.clock.ms, "initial_age": self._initial_age(resp["headers"])}
            # the new response supersedes the stored ones this request would have matched; a Vary: * entry never matches, so
            # the old Vary: * entries are dropped instead (they would pile up)
            if "*" in vary:
                keep = [x for x in keep if "*" not in x["vary"]]
            else:
                keep = [x for x in keep if not self._matches(x, req)]
            keep.append(e)
        self.entries[url] = keep

    def _refresh(self, e, notmod):
        """9111 4.3.4: a 304 updates the stored headers from its own and restarts the age."""
        for k, v in notmod["headers"].items():
            e["headers"][k] = v
        e["stored_at"] = self.clock.ms
        e["initial_age"] = self._initial_age(notmod["headers"])
        e["headers"].pop("age", None)

    # ---- one request
    def handle(self, req):
        self.urls.add(req["url"])
        if req["method"] in UNSAFE:
            return self._unsafe(req)
        rcc = parse_cc(req["headers"].get("cache-control"))
        if "no-store" in rcc:  # house rule: the cache is bypassed in both directions, nothing is looked up, stored or refreshed
            return self._reply(self._origin(req), "bypass", None)
        e = self._select(req)
        if e is not None and not self._usable_for(e, req):
            e = None
        if e is None:
            if "only-if-cached" in rcc:
                return self._reply({"status": 504, "headers": {}, "body": ""}, "only-if-cached", None)
            return self._fetch(req, None)
        ecc = parse_cc(e["headers"].get("cache-control"))
        age, life = self.age(e), self.lifetime(e["headers"])
        forced = "no-cache" in rcc or (delta(rcc, "max-age") is not None and age > delta(rcc, "max-age"))
        if age < life and not forced and "no-cache" not in ecc:
            return self._serve(e, "hit")
        if "only-if-cached" in rcc:
            return self._reply({"status": 504, "headers": {}, "body": ""}, "only-if-cached", None)
        stale_by = age - life
        stale_ok = not forced and not (
            "no-cache" in ecc or "must-revalidate" in ecc or "proxy-revalidate" in ecc or (self.cfg["strict_s_maxage"] and "s-maxage" in ecc))
        swr = delta(ecc, "stale-while-revalidate")
        if stale_ok and age >= life and swr is not None and stale_by < swr:
            if e not in self.pending:
                self.pending.append(e)
            return self._serve(e, "stale-while-revalidate")
        return self._fetch(req, e, sie=delta(ecc, "stale-if-error") if stale_ok else None, stale_by=stale_by)

    def _fetch(self, req, e, sie=None, stale_by=0):
        """Go to the origin (conditionally when `e` has a validator); `sie` is the stale-if-error window, None when not allowed."""
        headers = dict(req["headers"])
        for k in ("if-none-match", "if-modified-since"):
            headers.pop(k, None)
        if e is not None:
            if "etag" in e["headers"]:
                headers["if-none-match"] = e["headers"]["etag"]
            elif "last-modified" in e["headers"]:
                headers["if-modified-since"] = e["headers"]["last-modified"]
        try:
            resp = self.origin.fetch("GET", req["url"], headers)
        except OriginDown:
            resp = None
        failed = resp is None or resp["status"] in (500, 502, 503, 504)
        if failed:
            if e is not None and sie is not None and stale_by < sie:
                return self._serve(e, "stale-if-error")
            if resp is None:
                return self._reply({"status": 504, "headers": {}, "body": ""}, "gateway-timeout", None)
            return self._reply(resp, "origin-error", None)
        if resp["status"] == 304 and e is not None:
            self._refresh(e, resp)
            return self._serve(e, "revalidated")
        self._store(req, resp, replacing=e)
        return self._reply(resp, "miss" if e is None else "origin", None)

    def _unsafe(self, req):
        resp = self._origin(req)
        if resp["status"] < 400:  # 9111 4.4: only a non-error response to an unsafe method invalidates the URL
            self.entries[req["url"]] = []
        return self._reply(resp, "pass-through", None)

    def _origin(self, req):
        try:
            return self.origin.fetch(req["method"], req["url"], req["headers"])
        except OriginDown:
            return {"status": 504, "headers": {}, "body": ""}

    def _serve(self, e, source):
        hdrs = dict(e["headers"])
        hdrs["age"] = str(self.age(e))
        return {"status": 200, "headers": hdrs, "body": e["body"], "source": source, "age": self.age(e)}

    @staticmethod
    def _reply(resp, source, age):
        return {"status": resp["status"], "headers": dict(resp["headers"]), "body": resp["body"], "source": source, "age": age}

    def drain(self):
        """Run the background revalidations that stale-while-revalidate queued (5861 3: triggered by a request, never by the clock)."""
        queue, self.pending = self.pending, []
        for e in queue:
            url = next((u for u, es in self.entries.items() if e in es), None)
            if url is None:
                continue
            req = {"method": "GET", "url": url, "headers": dict(e["req_headers"])}
            self._fetch(req, e)

    def _get(self, req):
        return self.handle(req)

    def observe(self):
        stored = {u: len(self.entries.get(u, [])) for u in self.urls | set(self.origin.resources) | set(self.entries)}
        return {"origin": {"calls": self.origin.calls, "conditional": self.origin.conditional, "bodies_sent": self.origin.bodies_sent},
                "stored": stored, "pending": len(self.pending)}


def simulate(vec):
    """Play one http vector -> {responses, origin, stored, pending}. Raises SchemaError / ConfigError for a bad configuration."""
    clock = Clock()
    origin = Origin(clock, (vec.get("origin") or {}).get("resources", {}))
    cache = HttpSharedCache(clock, origin, vec["config"])
    responses = {}
    for s in vec["steps"]:
        op = s["op"]
        if op == "request":
            req = {"method": s.get("method", "GET"), "url": s["url"], "headers": dict(s.get("headers", {}))}
            r = cache.handle(req)
            if "as" in s:
                responses[s["as"]] = r
        elif op == "tick":
            clock.tick(s["s"])
        elif op == "origin_set":
            origin.resources[s["url"]] = s["resource"]
        elif op == "origin_down":
            origin.down = s["down"]
        elif op == "drain":
            cache.drain()
    obs = cache.observe()
    obs["responses"] = responses
    return obs
