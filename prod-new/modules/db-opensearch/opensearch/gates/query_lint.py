"""query_lint.py - static rules for a hot query (python3 standard library only). Shared by gates/query_gate.py and by
scripts/opensearch-check.sh, so there is ONE parse site. lint(body) returns a list of problems; fields(body) returns the set of
field names the query touches (filters, sorts, aggregations)."""

TOP = {"size", "query", "sort", "aggs", "_source", "search_after", "track_total_hits", "pit", "timeout", "from"}
FORBIDDEN_KEYS = {"script", "script_score", "script_fields", "scripted_metric", "runtime_mappings", "query_string",
                  "simple_query_string", "match_all", "more_like_this", "percolate", "inline", "stored_script", "_script"}
LEAF_MATCH = {"term", "terms", "match", "match_phrase", "prefix", "wildcard", "regexp", "fuzzy"}
MAX_SIZE = 100
MAX_AGG_SIZE = 100


def _walk(node, path=()):
    if isinstance(node, dict):
        for k, v in node.items():
            yield path, k, v
            yield from _walk(v, path + (k,))
    elif isinstance(node, list):
        for x in node:
            yield from _walk(x, path)


def lint(body):
    out = []
    if not isinstance(body, dict):
        return ["body is not an object"]
    extra = set(body) - TOP
    if extra:
        out.append("unknown top-level key(s) %s" % sorted(extra))
    size = body.get("size")
    if not isinstance(size, int) or isinstance(size, bool) or not (0 <= size <= MAX_SIZE):
        out.append("size must be an explicit integer 0..%d (got %r): unbounded result sets are refused" % (MAX_SIZE, size))
    frm = body.get("from", 0)
    if frm != 0:
        out.append("from=%r: deep pagination is refused, use search_after with a point in time" % (frm,))
    for path, k, v in _walk(body):
        if k in FORBIDDEN_KEYS:
            out.append("%s is refused (scripts, query_string and match_all are not hot-path queries)" % k)
        if k in ("wildcard", "regexp", "prefix") and isinstance(v, dict):
            for fld, spec in v.items():
                val = spec.get("value", spec.get("wildcard", spec.get("regexp", spec.get("prefix")))) if isinstance(spec, dict) else spec
                if isinstance(val, str) and (val[:1] in ("*", "?") or val.startswith(".*")):
                    out.append("leading wildcard on %s: it cannot use the term index and scans every term" % fld)
        if k == "terms" and isinstance(v, dict) and "field" in v:
            s = v.get("size")
            if not isinstance(s, int) or not (1 <= s <= MAX_AGG_SIZE):
                out.append("terms aggregation on %s needs an explicit size 1..%d" % (v["field"], MAX_AGG_SIZE))
        if k == "sort":
            for it in (v if isinstance(v, list) else [v]):
                names = [it] if isinstance(it, str) else list(it) if isinstance(it, dict) else []
                if "_script" in names or "_id" in names:
                    out.append("sort on %s is refused" % [n for n in names if n in ("_script", "_id")])
    return out


def fields(body):
    f = set()
    for path, k, v in _walk(body.get("query", {})):
        if k in LEAF_MATCH and isinstance(v, dict):
            f.update(v.keys())
        if k == "range" and isinstance(v, dict):
            f.update(v.keys())
        if k == "exists" and isinstance(v, dict) and "field" in v:
            f.add(v["field"])
    for it in body.get("sort", []) if isinstance(body.get("sort"), list) else [body.get("sort")] if body.get("sort") else []:
        f.update([it] if isinstance(it, str) else it.keys())
    for path, k, v in _walk(body.get("aggs", {})):
        if k == "field" and isinstance(v, str):
            f.add(v)
    return f
