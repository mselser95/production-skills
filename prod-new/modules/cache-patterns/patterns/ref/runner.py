"""runner.py -- runs the language-neutral vectors (patterns/vectors/*.json, schema in vectors/SCHEMA.md) against a reference.

usage: python3 -I -B runner.py [--vectors DIR] [--ref DIR] [--only REGEX] [--list] [--validate]
A vector is a scripted world: a clock, an origin with rows, a store, faults, a scripted random source, and steps. The run
produces ONE observation (results, herd, calls, store, origin, metrics, elapsed_ms) and `expect` is matched against it as a
subset. Another language's implementation reuses the JSON files and writes its own ~150-line runner from SCHEMA.md; this file
is the reference for what each op means.
Final line: "<N> ok, <M> failed". Exit 0 clean, 1 a vector failed or --only matched nothing, 2 a vector file is invalid.
"""
import importlib.util
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
OPERATORS = {"eq", "ge", "le", "gt", "lt", "ne"}
STEP_KEYS = {
    "tick": ({"ms"}, {"ms"}), "get": ({"key", "node", "as"}, {"key"}), "write": ({"key", "value", "node", "as"}, {"key", "value"}),
    "fault": ({"target", "on", "mode", "times", "ms"}, {"target", "on", "mode"}), "interleave": ({"tasks", "order", "abandon"}, {"tasks", "order"}),
    "herd": ({"key", "callers", "nodes", "as"}, {"key", "callers", "as"}), "drain": (set(), set()), "flush": (set(), set()),
    "crash": ({"node"}, set()), "evict": ({"key"}, {"key"}), "fill_many": ({"count", "prefix", "value"}, {"count", "prefix", "value"}),
}
EXPECT_KEYS = {"results", "herd", "calls", "store", "origin", "metrics", "elapsed_ms"}
TOP_KEYS = {"id", "title", "subject", "config", "store", "origin", "rng", "steps", "expect", "expect_config_error", "demonstrates"}
RESULT_KEYS = {"value", "source", "error", "waited_ms"}
HERD_KEYS = {"count", "errors", "values", "sources"}
STORE_CFG, ORIGIN_CFG = {"latency_ms", "lease_ttl_ms"}, {"rows", "load_latency_ms"}
SCHEMA_VERSION = 2
CALLS = ("origin_load", "origin_commit", "store_get", "store_set", "store_delete", "store_set_nx")


def load_ref(ref_dir):
    """Load a reference directory as a package under a unique name, so a mutated copy and the original can coexist."""
    name = "ref_%d" % len(sys.modules)
    spec = importlib.util.spec_from_file_location(name, os.path.join(ref_dir, "__init__.py"), submodule_search_locations=[ref_dir])
    pkg = importlib.util.module_from_spec(spec)
    sys.modules[name] = pkg
    spec.loader.exec_module(pkg)
    mod = importlib.import_module(name + ".patterns")
    mod.http_cache = importlib.import_module(name + ".http_cache")  # the shared-cache simulator (pattern `http`), see run_http
    mod.matview = importlib.import_module(name + ".matview")  # the materialized-view model (pattern `materialized_view`), see run_sim
    mod.inproc = importlib.import_module(name + ".inproc")  # the in-process cache model (pattern `in_process`), see run_sim
    return mod


HTTP_SUBJECT = "http_shared_cache"
HTTP_TOP = {"id", "title", "subject", "config", "origin", "steps", "expect", "demonstrates"}
HTTP_STEPS = {"request": ({"method", "url", "headers", "as"}, {"url"}), "tick": ({"s"}, {"s"}),
              "origin_set": ({"url", "resource"}, {"url", "resource"}), "origin_down": ({"down"}, {"down"}), "drain": (set(), set())}
HTTP_EXPECT = {"responses", "origin", "stored", "pending"}
HTTP_RESPONSE_KEYS = {"status", "body", "source", "age", "headers"}
HTTP_ORIGIN_KEYS = {"calls", "conditional", "bodies_sent"}
HTTP_RESOURCE_KEYS = {"status", "headers", "body", "body_by", "etag_by", "unsafe_status"}
HTTP_METHODS = {"GET", "POST", "PUT", "DELETE", "PATCH"}


# The two patterns that are scripts over their own model (like http, not get/write over a store). Each is declared here, strictly:
# subject -> (pattern, module, required config, optional config, {op: (allowed keys, required keys)}, expect keys, label key)
SIM_TOP = {"id", "title", "subject", "config", "origin", "steps", "expect", "expect_config_error", "demonstrates"}
SIMS = {
    "materialized_view": ("materialized_view", "matview",
        {"mode"}, {"cursor", "exclusion", "view", "aggregate", "period_ms", "duration_ms", "auto_refresh", "wait_fallback", "poll_ms"},
        {"tick": ({"ms"}, {"ms"}), "begin": ({"tx", "writes"}, {"tx", "writes"}), "commit": ({"tx", "as"}, {"tx"}), "abort": ({"tx"}, {"tx"}),
         "write": ({"writes", "as"}, {"writes"}), "refresh_start": ({"r", "mode", "as"}, {"r"}), "refresh_step": ({"r", "n"}, {"r", "n"}),
         "refresh_finish": ({"r", "as"}, {"r"}), "refresh_abandon": ({"r"}, {"r"}), "fail_refresh": ({"times"}, set()),
         "redeliver": ({"ids", "as"}, {"ids"}), "read": ({"key", "as"}, set()),
         "read_wait": ({"key", "position", "timeout_ms", "as"}, {"key", "position", "timeout_ms"})},
        {"results", "view", "source", "metrics"}, "as"),
    "in_process_cache": ("in_process", "inproc",
        {"max_entries"}, {"max_weight", "weigher", "ttl_ms", "expiry", "max_age_ms", "negative_ttl_ms", "max_negative_entries",
                          "cache_failures", "normalize", "max_key_len", "copy", "nodes", "fill_fence"},
        {"tick": ({"ms"}, {"ms"}), "get": ({"key", "node", "as"}, {"key", "as"}), "start_get": ({"caller", "key", "node"}, {"caller", "key"}),
         "complete_load": ({"key", "node", "fail", "nth"}, {"key"}), "origin_set": ({"key", "value"}, {"key", "value"}),
         "invalidate": ({"key", "node", "broadcast"}, {"key"}), "write": ({"key", "value", "node", "broadcast", "between"}, {"key", "value"}), "sweep": ({"node"}, set()),
         "fault": ({"on", "mode", "times"}, {"on", "mode"}), "mutate_result": ({"label", "set"}, {"label", "set"})},
        {"results", "nodes"}, "caller"),
}
SIM_PATTERNS = {v[0]: k for k, v in SIMS.items()}
SIM_METRICS = {
    "materialized_view": {"refreshes_ok", "refresh_failures", "refresh_skipped", "refresh_discarded", "consecutive_failures", "last_success_ms",
                          "last_rows_changed", "last_duration_ms", "as_of_age_ms", "stale_alert", "alert_after_ms", "source_scans", "fallbacks",
                          "rows_changed_total"},
    "in_process_cache": {"hits", "misses", "loads", "load_failures", "joined", "rejected", "bypassed", "negative_hits", "evictions_capacity",
                         "evictions_expired", "evictions_explicit", "size", "weight", "negative_entries", "fill_refused", "fence_entries"},
}


def validate_sim(doc, fname, subject):
    """Schema errors of a file of a pattern that is a script over its own model (see SIMS); strict like the others."""
    pattern, _mod, req, opt, steps, expect_keys, _label = SIMS[subject]
    errs, seen = [], set()
    for v in doc["vectors"]:
        vid = v.get("id") if isinstance(v, dict) else None
        tag = "%s:%s" % (fname, vid)
        if not isinstance(v, dict):
            errs.append("%s: a vector must be an object" % fname)
            continue
        if not isinstance(vid, str) or not re.fullmatch(pattern + r"\.[a-z0-9-]+", vid) or vid in seen:
            errs.append("%s: id must look like %s.slug and be unique" % (tag, pattern))
        seen.add(vid)
        for k in set(v) - SIM_TOP:
            errs.append("%s: unknown key %r" % (tag, k))
        for k in ("title", "subject", "config", "steps", "expect") if not v.get("expect_config_error") else ("title", "subject", "config"):
            if k not in v:
                errs.append("%s: missing %r" % (tag, k))
        if v.get("subject") != subject:
            errs.append("%s: subject must be %s" % (tag, subject))
        if not isinstance(v.get("config"), dict) or not isinstance(v.get("steps", []), list) or not isinstance(v.get("expect", {}), dict):
            errs.append("%s: config, expect must be objects and steps a list" % tag)
            continue
        for k in set(v["config"]) - req - opt:
            errs.append("%s: unknown config key %r" % (tag, k))
        for k in req - set(v["config"]):
            errs.append("%s: missing config key %r" % (tag, k))
        for k in set(v.get("origin") or {}) - {"rows"}:
            errs.append("%s: unknown origin key %r" % (tag, k))
        labels = set()
        for i, s in enumerate(v.get("steps", [])):
            op = s.get("op") if isinstance(s, dict) else None
            if op not in steps:
                errs.append("%s: step %d: unknown op %r" % (tag, i, op))
                continue
            allowed, required = steps[op]
            for k in set(s) - allowed - {"op"}:
                errs.append("%s: step %d (%s): unknown key %r" % (tag, i, op, k))
            for k in required - set(s):
                errs.append("%s: step %d (%s): missing %r" % (tag, i, op, k))
            for f in ("ms", "n", "times", "timeout_ms", "position", "nth"):
                if f in s and (not isinstance(s[f], int) or isinstance(s[f], bool) or s[f] < 0):
                    errs.append("%s: step %d: %s must be a non-negative integer" % (tag, i, f))
            for lab in (s.get("as"), s.get("caller"), s.get("between")):
                if lab is not None:
                    if lab in labels:
                        errs.append("%s: step %d: label %r is used twice" % (tag, i, lab))
                    labels.add(lab)
        for k in set(v.get("expect", {})) - expect_keys:
            errs.append("%s: unknown expect key %r" % (tag, k))
        for lab in v.get("expect", {}).get("results", {}):
            if lab not in labels:
                errs.append("%s: expect.results names %r, no step produces it" % (tag, lab))
        for k in v.get("expect", {}).get("metrics", {}):
            if k not in SIM_METRICS[subject]:
                errs.append("%s: expect.metrics names %r, which the model does not report" % (tag, k))
        for node, body in v.get("expect", {}).get("nodes", {}).items():
            for k in (body.get("metrics", {}) if isinstance(body, dict) else {}):
                if k not in SIM_METRICS[subject]:
                    errs.append("%s: expect.nodes.%s.metrics names %r, which the model does not report" % (tag, node, k))
    return errs


def run_sim(vec, ref, core):
    mod = getattr(ref, SIMS[vec["subject"]][1])
    try:
        obs = mod.simulate(vec)
    except core.SchemaError as e:
        return ["schema: %s" % e]
    except core.ConfigError as e:
        return [] if vec.get("expect_config_error") else ["config refused: %s" % e]
    except Exception as e:  # a bug in the model: the vector fails, never the whole run
        return ["crash %s: %s" % (type(e).__name__, e)]
    if vec.get("expect_config_error"):
        return ["config was accepted, the vector expects it refused"]
    out = []
    for k, want in vec["expect"].items():
        match(want, obs[k], k, out)
    return out


def validate_http(doc, fname):
    """Schema errors of a file of the `http` pattern (schema 2, different vector keys: see vectors/SCHEMA.md, "The http pattern")."""
    errs, seen = [], set()
    for v in doc["vectors"]:
        vid = v.get("id") if isinstance(v, dict) else None
        tag = "%s:%s" % (fname, vid)
        if not isinstance(v, dict):
            errs.append("%s: a vector must be an object" % fname)
            continue
        if not isinstance(vid, str) or not re.fullmatch(r"http\.[a-z0-9-]+", vid) or vid in seen:
            errs.append("%s: id must look like http.slug and be unique" % tag)
        seen.add(vid)
        for k in set(v) - HTTP_TOP:
            errs.append("%s: unknown key %r" % (tag, k))
        for k in ("title", "subject", "config", "steps", "expect"):
            if k not in v:
                errs.append("%s: missing %r" % (tag, k))
        if v.get("subject") != HTTP_SUBJECT:
            errs.append("%s: subject must be %s" % (tag, HTTP_SUBJECT))
        if not isinstance(v.get("config"), dict) or not isinstance(v.get("steps"), list) or not isinstance(v.get("expect"), dict):
            errs.append("%s: config, expect must be objects and steps a list" % tag)
            continue
        origin = v.get("origin") or {}
        for k in set(origin) - {"resources"}:
            errs.append("%s: unknown origin key %r" % (tag, k))
        resources = list((origin.get("resources") or {}).values()) + [s["resource"] for s in v["steps"] if isinstance(s, dict) and isinstance(s.get("resource"), dict)]
        for r in resources:
            for k in set(r) - HTTP_RESOURCE_KEYS:
                errs.append("%s: unknown resource key %r" % (tag, k))
            for k in r.get("headers", {}):
                if k != k.lower():
                    errs.append("%s: resource header %r must be lower case" % (tag, k))
        labels = set()
        for i, s in enumerate(v["steps"]):
            op = s.get("op") if isinstance(s, dict) else None
            if op not in HTTP_STEPS:
                errs.append("%s: step %d: unknown op %r" % (tag, i, op))
                continue
            allowed, required = HTTP_STEPS[op]
            for k in set(s) - allowed - {"op"}:
                errs.append("%s: step %d (%s): unknown key %r" % (tag, i, op, k))
            for k in required - set(s):
                errs.append("%s: step %d (%s): missing %r" % (tag, i, op, k))
            if op == "tick" and (not isinstance(s.get("s"), int) or isinstance(s.get("s"), bool) or s["s"] < 0):
                errs.append("%s: step %d: s must be a non-negative integer (seconds)" % (tag, i))
            if op == "request":
                if s.get("method", "GET") not in HTTP_METHODS:
                    errs.append("%s: step %d: method must be one of %s" % (tag, i, sorted(HTTP_METHODS)))
                for k in s.get("headers", {}):
                    if k != k.lower():
                        errs.append("%s: step %d: request header %r must be lower case" % (tag, i, k))
            if "as" in s:
                if s["as"] in labels:
                    errs.append("%s: step %d: label %r is used twice" % (tag, i, s["as"]))
                labels.add(s["as"])
        for k in set(v["expect"]) - HTTP_EXPECT:
            errs.append("%s: unknown expect key %r" % (tag, k))
        for lab, want in v["expect"].get("responses", {}).items():
            if lab not in labels:
                errs.append("%s: expect.responses names %r, no step produces it" % (tag, lab))
            for f in set(want if isinstance(want, dict) else {}) - HTTP_RESPONSE_KEYS:
                errs.append("%s: expect.responses.%s: unknown field %r" % (tag, lab, f))
        for f in set(v["expect"].get("origin", {})) - HTTP_ORIGIN_KEYS:
            errs.append("%s: expect.origin: unknown field %r" % (tag, f))
    return errs


def validate(doc, subjects, fname="?"):
    """Schema errors of one vector file, as strings. Strict: an unknown key is an error, never ignored."""
    errs = []
    if isinstance(doc, dict) and doc.get("pattern") == "http" and set(doc) == {"schema", "pattern", "vectors"} and doc["schema"] == SCHEMA_VERSION \
            and isinstance(doc["vectors"], list) and doc["vectors"]:
        return validate_http(doc, fname)
    if isinstance(doc, dict) and doc.get("pattern") in SIM_PATTERNS and set(doc) == {"schema", "pattern", "vectors"} and doc["schema"] == SCHEMA_VERSION \
            and isinstance(doc["vectors"], list) and doc["vectors"]:
        return validate_sim(doc, fname, SIM_PATTERNS[doc["pattern"]])
    if not isinstance(doc, dict) or set(doc) != {"schema", "pattern", "vectors"}:
        return ["%s: top level must be exactly {schema, pattern, vectors}" % fname]
    if doc["schema"] != SCHEMA_VERSION:
        errs.append("%s: schema must be %d" % (fname, SCHEMA_VERSION))
    if not isinstance(doc["pattern"], str) or not isinstance(doc["vectors"], list) or not doc["vectors"]:
        return errs + ["%s: pattern must be a string and vectors a non-empty list" % fname]
    seen = set()
    for v in doc["vectors"]:
        vid = v.get("id") if isinstance(v, dict) else None
        tag = "%s:%s" % (fname, vid)
        if not isinstance(v, dict):
            errs.append("%s: a vector must be an object" % fname)
            continue
        if not isinstance(vid, str) or not re.fullmatch(r"[a-z0-9_]+\.[a-z0-9-]+", vid):
            errs.append("%s: id must look like pattern.slug" % tag)
        elif not vid.startswith(doc["pattern"] + "."):
            errs.append("%s: id must start with the file's pattern %r" % (tag, doc["pattern"]))
        elif vid in seen:
            errs.append("%s: duplicate id" % tag)
        seen.add(vid)
        for k in set(v) - TOP_KEYS:
            errs.append("%s: unknown key %r" % (tag, k))
        for key, allowed in (("store", STORE_CFG), ("origin", ORIGIN_CFG)):
            for k in set(v.get(key) or {}) - allowed:
                errs.append("%s: unknown %s key %r" % (tag, key, k))
        for k in ("title", "subject", "config", "steps", "expect"):
            if k not in v:
                errs.append("%s: missing %r" % (tag, k))
        if v.get("subject") not in subjects:
            errs.append("%s: unknown subject %r" % (tag, v.get("subject")))
        if not isinstance(v.get("config"), dict) or not isinstance(v.get("steps"), list) or not isinstance(v.get("expect"), dict):
            errs.append("%s: config, expect must be objects and steps a list" % tag)
            continue
        labels = set()
        for i, s in enumerate(v["steps"]):
            op = s.get("op") if isinstance(s, dict) else None
            if op not in STEP_KEYS:
                errs.append("%s: step %d: unknown op %r (a real sleep is not an op: use tick)" % (tag, i, op))
                continue
            allowed, required = STEP_KEYS[op]
            for k in set(s) - allowed - {"op"}:
                errs.append("%s: step %d (%s): unknown key %r" % (tag, i, op, k))
            for k in required - set(s):
                errs.append("%s: step %d (%s): missing %r" % (tag, i, op, k))
            for k in ("ms", "times", "callers", "count"):
                if k in s and (not isinstance(s[k], int) or isinstance(s[k], bool) or s[k] < 0):
                    errs.append("%s: step %d (%s): %s must be a non-negative integer" % (tag, i, op, k))
            if op == "fault" and (s.get("target") not in ("store", "origin", "bus") or s.get("mode") not in ("fail", "drop", "slow")):
                errs.append("%s: step %d: fault target must be store|origin|bus and mode fail|drop|slow" % (tag, i))
            if "as" in s:
                lab = s["as"]
                if lab in labels:
                    errs.append("%s: step %d: label %r is used twice" % (tag, i, lab))
                labels.add(lab)
            if op == "interleave":
                tasks = s.get("tasks")
                if not isinstance(tasks, list) or not tasks:
                    errs.append("%s: step %d: tasks must be a non-empty LIST of {name, do, key, ...} (order is the list order)" % (tag, i))
                    continue
                names = []
                for t in tasks:
                    if not isinstance(t, dict) or "name" not in t or t.get("do") not in ("get", "write") or "key" not in t or set(t) - {"name", "do", "key", "value", "node"}:
                        errs.append("%s: step %d: a task must be {name, do: get|write, key, [value], [node]}: %r" % (tag, i, t))
                        continue
                    if t["name"] in names:
                        errs.append("%s: step %d: task name %r is used twice" % (tag, i, t["name"]))
                    names.append(t["name"])
                    labels.add(t["name"])
                for name in list(s.get("order", [])) + list(s.get("abandon", [])):
                    if isinstance(name, dict) and set(name) == {"evict"} and isinstance(name["evict"], str):
                        continue  # an eviction between two steps: {"evict": key}
                    if name not in names:
                        errs.append("%s: step %d: %r is not a task" % (tag, i, name))
        for k in set(v["expect"]) - EXPECT_KEYS:
            errs.append("%s: unknown expect key %r" % (tag, k))
        for k, allowed in (("results", RESULT_KEYS), ("herd", HERD_KEYS)):
            for lab, want in v["expect"].get(k, {}).items():
                if lab not in labels:
                    errs.append("%s: expect.%s names %r, no step produces it" % (tag, k, lab))
                for f in set(want if isinstance(want, dict) else {}) - allowed:
                    errs.append("%s: expect.%s.%s: unknown field %r" % (tag, k, lab, f))
        for c in set(v["expect"].get("calls", {})) - set(CALLS):
            errs.append("%s: expect.calls: unknown counter %r" % (tag, c))
        if v.get("expect_config_error") and v["steps"]:
            errs.append("%s: a config-error vector has no steps" % tag)
        rng = v.get("rng", [0.5])
        if not (isinstance(rng, list) and rng and all(isinstance(x, (int, float)) and 0 <= x <= 1 for x in rng)) and not (
                isinstance(rng, dict) and set(rng) == {"sweep"} and isinstance(rng["sweep"], int) and rng["sweep"] > 0):
            errs.append("%s: rng must be a list of numbers in [0,1] or {sweep: n}" % tag)
    return errs


def match(want, got, path, out):
    """Subset match. An operator object compares a number; an absent key matches null; a list matches exactly."""
    if isinstance(want, dict) and want and set(want) <= OPERATORS:
        ok = isinstance(got, (int, float)) and not isinstance(got, bool)
        for op, n in want.items():
            ok = ok and {"eq": got == n, "ne": got != n, "ge": got >= n, "le": got <= n, "gt": got > n, "lt": got < n}[op]
        if not ok:
            out.append("%s: want %s, got %r" % (path, json.dumps(want), got))
    elif isinstance(want, dict):
        if got is None and any(x is not None for x in want.values()):
            out.append("%s: want %s, got absent" % (path, json.dumps(want)))
            return
        for k, w in want.items():
            match(w, (got or {}).get(k) if isinstance(got, dict) or got is None else None, path + "." + k, out)
    elif want != got:
        out.append("%s: want %s, got %r" % (path, json.dumps(want), got))


def run_http(vec, ref, core):
    try:
        obs = ref.http_cache.simulate(vec)
    except (core.SchemaError, core.ConfigError) as e:
        return ["schema: %s" % e]
    except Exception as e:  # a bug in the simulator: the vector fails, never the whole run
        return ["crash %s: %s" % (type(e).__name__, e)]
    out = []
    for k, want in vec["expect"].items():
        match(want, obs[k], k, out)
    return out


def run_vector(vec, ref):
    """-> list of problems (empty = the vector passes)."""
    core = sys.modules[ref.__name__.rsplit(".", 1)[0] + ".core"]
    if vec.get("subject") == HTTP_SUBJECT:
        return run_http(vec, ref, core)
    if vec.get("subject") in SIMS:
        return run_sim(vec, ref, core)
    world = ref.World(vec)
    try:
        subj = ref.SUBJECTS[vec["subject"]](world, vec["config"])
    except core.SchemaError as e:
        return ["schema: %s" % e]
    except core.ConfigError as e:
        return [] if vec.get("expect_config_error") else ["config refused: %s" % e]
    if vec.get("expect_config_error"):
        return ["config was accepted, the vector expects it refused"]
    results, herd = {}, {}
    for s in vec["steps"]:
        if s.get("op") not in STEP_KEYS:
            return ["schema: unknown op %r" % s.get("op")]
    for k in vec["expect"]:
        if k not in EXPECT_KEYS:
            return ["schema: unknown expect key %r" % k]
    try:
        for s in vec["steps"]:
            op = s["op"]
            if op == "tick":
                world.clock.tick(s["ms"])
                subj.on_tick()
            elif op in ("get", "write"):
                node = world.node(s.get("node", "n0"))
                t = subj.get(node, s["key"]) if op == "get" else subj.write(node, s["key"], s["value"])
                r = core.finish(t.gen)
                if "as" in s:
                    results[s["as"]] = r
            elif op == "fault":
                world.faults.add(s["target"], s["on"], s["mode"], s.get("times", 1), s.get("ms", 0))
            elif op == "interleave":
                tasks = {t["name"]: _task(subj, world, t) for t in s["tasks"]}
                for n in s["order"]:
                    if isinstance(n, dict):
                        world.store.evict(n["evict"])
                    else:
                        tasks[n].step()
                for n in s.get("abandon", []):
                    tasks[n].abandon()
                for n, t in tasks.items():
                    steps = 0
                    while not t.done:
                        t.step()
                        steps += 1
                        if steps > core.MAX_STEPS:
                            raise core.Livelock("task %s" % n)
                    if n not in s.get("abandon", []):
                        results[n] = t.result
            elif op == "herd":
                nodes = s.get("nodes", ["n0"])
                tasks = [subj.get(world.node(nodes[i % len(nodes)]), s["key"]) for i in range(s["callers"])]
                core.round_robin(tasks)
                srcs = {}
                for t in tasks:
                    srcs[t.result["source"]] = srcs.get(t.result["source"], 0) + 1
                herd[s["as"]] = {"count": len(tasks), "values": sorted({json.dumps(t.result["value"]) for t in tasks}),
                                 "sources": srcs, "errors": sum(1 for t in tasks if t.result["error"])}
            elif op == "drain":
                subj.drain()
            elif op == "flush":
                subj.flush()
            elif op == "evict":
                world.store.evict(s["key"])
            elif op == "crash":
                subj.crash(s.get("node", "n0"))
            elif op == "fill_many":
                subj.fill_many(s["count"], s["prefix"], s["value"])
    except Exception as e:  # a livelock, a bug in the subject: the vector fails, never the whole run
        return ["crash %s: %s" % (type(e).__name__, e)]
    calls = {"origin_load": world.origin.calls.get("load", 0), "origin_commit": world.origin.calls.get("commit", 0),
             "store_get": world.store.calls.get("get", 0), "store_set": world.store.calls.get("set", 0),
             "store_delete": world.store.calls.get("delete", 0), "store_set_nx": world.store.calls.get("set_nx", 0)}
    obs = {"results": results, "herd": herd, "calls": calls, "store": world.store.live_items(), "origin": dict(world.origin.rows),
           "metrics": subj.observe(), "elapsed_ms": world.clock.ms}
    out = ["metrics: unknown metric %r (this subject reports %s)" % (m, sorted(obs["metrics"])) for m in vec["expect"].get("metrics", {}) if m not in obs["metrics"]]
    for k, want in vec["expect"].items():
        match(want, obs[k], k, out)
    return out


def _task(subj, world, t):
    node = world.node(t.get("node", "n0"))
    return subj.get(node, t["key"]) if t["do"] == "get" else subj.write(node, t["key"], t["value"])


def read_vectors(vdir):
    docs = {}
    for fn in sorted(os.listdir(vdir)):
        if fn.endswith(".json"):
            with open(os.path.join(vdir, fn)) as f:
                docs[fn] = json.load(f)
    return docs


def main(argv):
    vdir, rdir, only, mode = os.path.join(HERE, "..", "vectors"), HERE, None, "run"
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("--list", "--validate"):
            mode = a[2:]
        elif a in ("--vectors", "--ref", "--only") and i + 1 < len(argv):
            i += 1
            if a == "--vectors":
                vdir = argv[i]
            elif a == "--ref":
                rdir = argv[i]
            else:
                only = re.compile(argv[i])
        else:
            print("runner: bad argument %s" % a)
            return 2
        i += 1
    ref = load_ref(rdir)
    docs = read_vectors(vdir)
    errs = [e for fn, d in docs.items() for e in validate(d, ref.SUBJECTS, fn)]
    for e in errs:
        print("INVALID " + e)
    if errs:
        return 2
    vecs = [v for d in docs.values() for v in d["vectors"] if only is None or only.search(v["id"])]
    if mode == "list":
        for v in vecs:
            print(v["id"])
        return 0
    if mode == "validate":
        print("%d vectors valid" % len(vecs))
        return 0
    if not vecs:
        print("FAIL: --only matched no vector")
        return 1
    ok = bad = 0
    for v in vecs:
        problems = run_vector(v, ref)
        if problems:
            bad += 1
            print("FAIL %s: %s" % (v["id"], "; ".join(problems)[:300]))
        else:
            ok += 1
            print("ok %s" % v["id"])
    print("%d ok, %d failed" % (ok, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
