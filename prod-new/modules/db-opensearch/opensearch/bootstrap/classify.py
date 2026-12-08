"""classify.py - the ONE classifier of migration operations (python3 standard library only). bootstrap/migrate.py runs it before touching
the cluster; scripts/opensearch-check.sh loads THIS file and runs it over the migration files, so the check and the runner can never drift.
Everything is an ALLOWLIST: an operation kind (method + parsed path), a body shape per kind, template settings from conf/migration-limits.json
(pinned by checksum in the check), mappings strict at every level, ISM policies classified by ACTION. Functions raise Refuse(code, message);
the pure *_loss functions return a reason string when a change would destroy or shorten something (the destructive lane), else None."""
import fnmatch
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
LIMITS = json.load(open(os.path.join(HERE, "..", "conf", "migration-limits.json")))
NAME = r"[a-z][a-z0-9_-]{0,60}"
ANAME = r"app-[a-z0-9][a-z0-9_-]{0,60}"
KINDS = [
    ("component_template", "PUT", r"^/_component_template/(%s)$" % NAME),
    ("index_template", "PUT", r"^/_index_template/(%s)$" % NAME),
    ("ism_policy", "PUT", r"^/_plugins/_ism/policies/(%s)$" % NAME),
    ("create_index", "PUT", r"^/(%s)$" % ANAME),
    ("aliases", "POST", r"^/_aliases$"),
    ("add_mapping", "PUT", r"^/(%s)/_mapping$" % ANAME),
    ("update_settings", "PUT", r"^/(%s)/_settings$" % ANAME),
    ("reindex", "POST", r"^/_reindex$"),
    ("snapshot_repo", "PUT", r"^/_snapshot/(%s)$" % NAME),
    ("ism_add", "POST", r"^/_plugins/_ism/add/(%s)$" % ANAME),
    ("delete_index", "DELETE", r"^/(%s)$" % ANAME),
]
SETTINGS_OK = {"index.refresh_interval", "index.number_of_replicas", "index.search.slowlog.threshold.query.warn",
               "index.search.slowlog.threshold.query.info", "index.search.slowlog.threshold.fetch.warn"}
DUR = {"s": 1, "m": 60, "h": 3600, "d": 86400}


def _depth(x, n=0):
    if n > LIMITS["max_depth"]:
        raise Refuse(2, "nested deeper than the pinned %d levels" % LIMITS["max_depth"])
    for v in (x.values() if isinstance(x, dict) else x if isinstance(x, list) else ()):
        _depth(v, n + 1)


def strict_loads(raw):
    """json.loads that REFUSES what the server's parser might read differently or not at all: a duplicate key (the last would silently win), NaN / Infinity /
    an overflowing float (json.dumps would send them as bare tokens), a byte-order mark or any encoding but UTF-8, a document over the pinned size or depth."""
    if isinstance(raw, str):
        try:
            raw = raw.encode("utf-8")
        except UnicodeEncodeError:
            raise Refuse(2, "not UTF-8 (a lone surrogate)")
    if len(raw) > LIMITS["max_file_bytes"]:
        raise Refuse(2, "too large: %d bytes, the pinned ceiling is %d" % (len(raw), LIMITS["max_file_bytes"]))
    if raw.startswith(b"\xef\xbb\xbf"):
        raise Refuse(2, "starts with a byte-order mark (BOM)")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise Refuse(2, "not UTF-8")

    def hook(pairs):
        ks = [k for k, _ in pairs]
        if len(ks) != len(set(ks)):
            raise Refuse(2, "duplicate JSON key(s) %s" % sorted({k for k in ks if ks.count(k) > 1}))
        return dict(pairs)

    def const(c):
        raise Refuse(2, "the non-finite number %s is not JSON" % c)

    def flt(t):
        v = float(t)
        if v != v or v in (float("inf"), float("-inf")):
            raise Refuse(2, "the number %s overflows to a non-finite float" % t[:20])
        return v
    def integer(t):
        if len(t) > 40:
            raise Refuse(2, "an integer of %d digits" % len(t))
        return int(t)
    try:
        doc = json.loads(text, object_pairs_hook=hook, parse_constant=const, parse_float=flt, parse_int=integer)
        _depth(doc)
    except RecursionError:
        raise Refuse(2, "nested too deeply to parse")
    except json.JSONDecodeError as e:
        raise Refuse(2, "not valid JSON (%s)" % e)
    except ValueError as e:
        raise Refuse(2, "not valid JSON (%s)" % str(e)[:80])
    return doc


class Refuse(Exception):
    def __init__(self, code, msg):
        super().__init__(msg)
        self.code, self.msg = code, msg


def flat(d, pre=""):
    out = {}
    for k, v in d.items():
        if isinstance(v, dict) and v:
            out.update(flat(v, pre + k + "."))
        else:
            out[pre + k] = v
    return out


def norm_path(p):
    if not isinstance(p, str) or not p.startswith("/") or len(p) > 200:
        raise Refuse(2, "path %r is not a plain absolute path" % (p,))
    if re.search(r"[%?#\\\s\x00-\x1f,*]|//|/\.{1,2}(/|$)", p) or (len(p) > 1 and p.endswith("/")) or "_all" in p.split("/"):
        raise Refuse(2, "path %r: percent-encoding, query strings, double or trailing slashes, dot segments, commas, wildcards and _all are refused" % p)
    return p


def classify(name, op):
    """-> (kind, object name). Refuses every operation that is not an allowlisted kind."""
    m, p = op.get("method"), norm_path(op.get("path"))
    if m not in ("PUT", "POST", "DELETE"):
        raise Refuse(2, "%s: method %r must be an exact upper-case PUT, POST or DELETE" % (name, m))
    for kind, km, rx in KINDS:
        mt = re.match(rx, p)
        if m == km and mt:
            return kind, (mt.group(1) if mt.groups() else None)
    raise Refuse(2, "%s: %s %s is not an allowed migration operation" % (name, m, p))


def secs(x):
    return int(x[:-1]) * DUR[x[-1]] if re.fullmatch(r"[0-9]+[smhd]", str(x)) else None


ANALYSIS_KEY = re.compile(r"index\.analysis\.(analyzer|normalizer)\.([a-z][a-z0-9_]{0,40})\.(type|tokenizer|filter)")


def check_analysis(name, kind, k, v):
    """Analysis is a GRAMMAR, not a prefix: only a custom analyzer / normalizer built from the pinned built-in tokenizer and filters. Anything that can name a
    file (synonyms_path, stopwords_path, rules_path), run a script (predicate_token_filter) or a regex (pattern) lives in a filter / char_filter / tokenizer
    DEFINITION, which is not expressible here."""
    A = LIMITS["analysis"]
    m = ANALYSIS_KEY.fullmatch(k)
    ok = m is not None
    if ok and m.group(3) == "type":
        ok = isinstance(v, str) and v in A["types"]
    elif ok and m.group(3) == "tokenizer":
        ok = m.group(1) == "analyzer" and isinstance(v, str) and v in A["tokenizers"]
    elif ok:
        ok = isinstance(v, list) and all(isinstance(x, str) and x in A["filters"] for x in v)
    if not ok:
        raise Refuse(2, "%s: %s: analysis setting %s=%r is not in the pinned analysis grammar (custom analyzer/normalizer over tokenizers %s and filters %s; no filter/char_filter/tokenizer definitions)" % (name, kind, k, v, A["tokenizers"], A["filters"]))


def check_settings(name, kind, s):
    fl = flat(s)
    for k, v in fl.items():
        if k.startswith("index.analysis."):
            check_analysis(name, kind, k, v)
            continue
        rule = LIMITS["template_settings"].get(k)
        if rule is None:
            raise Refuse(2, "%s: %s: setting %s is not allowlisted (blocks, hidden, routing ... are refused)" % (name, kind, k))
        ok = (isinstance(rule[0], int) and isinstance(v, int) and not isinstance(v, bool) and rule[0] <= v <= rule[1]) or (not isinstance(rule[0], int) and str(v) in rule)
        if not ok:
            raise Refuse(2, "%s: %s: setting %s=%r is outside the pinned values %s" % (name, kind, k, v, rule))


def check_mappings(name, kind, m):
    def walk(node, path):
        if node.get("dynamic") != "strict":
            raise Refuse(2, "%s: %s: %s must be dynamic strict at every object level" % (name, kind, path))
        if not isinstance(node, dict) or set(node) - {"dynamic", "properties", "_meta", "type"} or node.get("type", "object") != "object":
            raise Refuse(2, "%s: %s: %s carries keys outside dynamic/properties/_meta (dynamic_templates, runtime ... refused)" % (name, kind, path))
        for f, d in (node.get("properties") or {}).items():
            field(f, d, path)

    def field(f, d, path):
        if not isinstance(d, dict) or ("type" not in d and "properties" not in d):
            raise Refuse(2, "%s: %s: field %s needs an explicit type" % (name, kind, f))
        t = d.get("type", "object")
        if t not in LIMITS["field_types"]:
            raise Refuse(2, "%s: %s: field %s has type %r outside the pinned types %s" % (name, kind, f, t, LIMITS["field_types"]))
        if set(d) - set(LIMITS["field_keys"]):
            raise Refuse(2, "%s: %s: field %s carries keys %s outside the pinned field keys (enabled, subobjects, ...)" % (name, kind, f, sorted(set(d) - set(LIMITS["field_keys"]))))
        if "fields" in d:  # multi-fields: the same type and key allowlists, at any depth
            if not isinstance(d["fields"], dict):
                raise Refuse(2, "%s: %s: field %s: fields must be an object" % (name, kind, f))
            for sf, sd in d["fields"].items():
                field(f + "." + sf, sd, path)
        if "properties" in d or t == "object":
            walk(d, path + "." + f)
    walk(m, "mappings")


def same(a, b):
    """Equality that does not read 100.0 as 100 or True as 1: the JSON texts must be identical."""
    return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)


def in_family(ix):
    return isinstance(ix, str) and any(fnmatch.fnmatchcase(ix, p) for p in LIMITS["index_patterns"])


def alias_ok(a):
    return isinstance(a, str) and re.fullmatch(LIMITS["alias_regex"], a) is not None


def check_aliases_map(name, kind, al):
    for a, v in (al or {}).items():
        if not alias_ok(a) or not isinstance(v or {}, dict) or set(v or {}) - {"is_write_index"}:
            raise Refuse(2, "%s: %s: alias %s must match the pinned family %s with is_write_index only (no filter, routing, hidden)" % (name, kind, a, LIMITS["alias_regex"]))


def ism_paths(pol):
    """-> minimum seconds from the default state to a state holding a delete ACTION (None when no delete is reachable)."""
    st = {s["name"]: s for s in pol["states"]}
    best = {pol["default_state"]: 0}
    todo = [pol["default_state"]]
    while todo:
        n = todo.pop()
        for t in st[n].get("transitions", []):
            c = secs((t.get("conditions") or {}).get("min_index_age")) or 0
            if t["state_name"] in st and best[n] + c < best.get(t["state_name"], 1 << 60):
                best[t["state_name"]] = best[n] + c
                todo.append(t["state_name"])
    cand = [best[n] for n, s in st.items() if n in best and any("delete" in a for a in s.get("actions", []))]
    return min(cand) if cand else None


def check_body(name, kind, obj, op, doc):
    b = op.get("body")
    bad = lambda why: (_ for _ in ()).throw(Refuse(2, "%s: %s: %s" % (name, kind, why)))
    if op.get("ignore_error_types", ["resource_already_exists_exception"]) != ["resource_already_exists_exception"]:
        bad("ignore_error_types may only name resource_already_exists_exception")
    if kind == "delete_index":
        if b is not None:
            bad("a DELETE carries no body")
        g = doc.get("guard") or {}
        if doc.get("destructive") is not True or not isinstance(g.get("max_docs"), int) or g["max_docs"] < 0 or g.get("index") != obj:
            raise Refuse(5, "%s: DELETE needs destructive:true and guard {index: %s, max_docs}: a guard names the object it protects" % (name, obj))
        return
    if not isinstance(b, dict):
        bad("needs an object body")
    if kind == "create_index":
        if set(b) - {"aliases"}:
            bad("an index create may carry only aliases (settings and mappings come from the template)")
        check_aliases_map(name, kind, b.get("aliases"))
        if b.get("aliases") and not in_family(obj):
            bad("an index carrying aliases must match the pinned index patterns %s, not %r" % (LIMITS["index_patterns"], obj))
    elif kind == "aliases":
        if set(b) != {"actions"}:
            bad("only {actions: [...]}")
        if not isinstance(b["actions"], list):
            bad("actions must be a list")
        wr = [v.get("alias") for a in b["actions"] if isinstance(a, dict) and "add" in a and isinstance(a["add"], dict) for v in [a["add"]] if v.get("is_write_index") is True]
        if len(wr) != len(set(wr)):
            bad("two actions make the same alias write index")
        for act in b["actions"]:
            if not isinstance(act, dict) or list(act) not in (["add"], ["remove"]):
                bad("only add / remove actions (remove_index would delete an index)")
            kk, v = next(iter(act.items()))
            if not isinstance(v, dict) or set(v) - {"index", "alias", "is_write_index"} or not alias_ok(v.get("alias")):
                bad("add/remove take index, alias (the pinned family %s), is_write_index only" % LIMITS["alias_regex"])
            if v.get("is_write_index") is True and str(v.get("index", "")).endswith("*"):
                bad("is_write_index true on a wildcard index is ambiguous")
            if not re.fullmatch(r"app-[a-z0-9][a-z0-9_-]*" + (r"\*?" if kk == "add" else ""), str(v.get("index", ""))):
                bad("index must be an app-* name (a trailing * only on add)")
            if not in_family(v["index"]):
                bad("index %r is outside the pinned index patterns %s" % (v["index"], LIMITS["index_patterns"]))
    elif kind == "add_mapping":
        if set(b) != {"properties"}:
            bad("only {properties: {...}}")
        check_mappings(name, kind, {"dynamic": "strict", "properties": b["properties"]})
    elif kind == "update_settings":
        fl = flat(b)
        if not fl or set(fl) - SETTINGS_OK:
            bad("setting key(s) %s are not allowlisted" % sorted(set(fl) - SETTINGS_OK))
        check_settings(name, kind, b)  # the VALUES, against the same pinned table the templates use
    elif kind == "reindex":
        s, d = b.get("source"), b.get("dest")
        if set(b) != {"source", "dest"} or not isinstance(s, dict) or not isinstance(d, dict) or set(s) != {"index"} or set(d) != {"index"}:
            bad("only {source: {index}, dest: {index}}: a remote or query source is refused")
        if not (isinstance(s["index"], str) and isinstance(d["index"], str) and re.fullmatch(ANAME, s["index"]) and re.fullmatch(ANAME, d["index"]) and s["index"] != d["index"]):
            bad("source and dest must be two distinct concrete app-* indices")
        if not (in_family(s["index"]) and in_family(d["index"])):
            bad("reindex source %r and dest %r must both match the pinned index patterns %s" % (s["index"], d["index"], LIMITS["index_patterns"]))
    elif kind in ("component_template", "index_template"):
        names = LIMITS["component_names" if kind == "component_template" else "index_template_names"]
        if obj not in names:
            bad("template name %s is not one of the pinned names %s" % (obj, names))
        keys = {"template", "_meta", "version"} | ({"index_patterns", "composed_of", "priority"} if kind == "index_template" else set())
        if set(b) - keys:
            bad("keys %s are not allowed (data_stream, allow_auto_create, ...)" % sorted(set(b) - keys))
        if kind == "index_template":
            if not same(b.get("index_patterns"), LIMITS["index_patterns"]) or not same(b.get("priority"), LIMITS["priority"]):
                bad("index_patterns must be exactly %s with priority %s (no shadow or prefix patterns)" % (LIMITS["index_patterns"], LIMITS["priority"]))
            if not b.get("composed_of") or any(c not in LIMITS["component_names"] for c in b["composed_of"]):
                bad("composed_of may only name %s" % LIMITS["component_names"])
        t = b.get("template", {})
        if not isinstance(t, dict) or set(t) - {"settings", "mappings", "aliases"} or (kind == "component_template" and "aliases" in t):
            bad("template may carry settings, mappings (and aliases on an index template) only")
        if "settings" in t:
            check_settings(name, kind, t["settings"])
        if "mappings" in t:
            check_mappings(name, kind, t["mappings"])
        check_aliases_map(name, kind, t.get("aliases"))
    elif kind == "ism_policy":
        L = LIMITS["ism"]
        if obj not in L["policy_names"] or set(b) != {"policy"}:
            bad("only {policy} named one of %s" % L["policy_names"])
        pol = b["policy"]
        if set(pol) - {"description", "default_state", "states", "ism_template"}:
            bad("policy keys outside description/default_state/states/ism_template")
        for s in pol.get("states", []):
            if set(s) - {"name", "actions", "transitions"}:
                bad("state %s carries unknown keys" % s.get("name"))
            for a in s.get("actions", []):
                an = [k for k in a if k not in ("retry", "timeout")]
                if len(an) != 1 or an[0] not in L["allowed_actions"]:
                    bad("action %s is not allowed (allowed: %s): close, shrink, force_merge, replica_count ... are refused" % (an, L["allowed_actions"]))
                arg = a[an[0]]
                if not isinstance(arg, dict) or set(arg) - set(L["action_keys"][an[0]]):
                    bad("action %s carries keys outside %s" % (an[0], L["action_keys"][an[0]]))
                if "retry" in a and (not isinstance(a["retry"], dict) or set(a["retry"]) - {"count", "backoff", "delay"}):
                    bad("action %s: retry takes count, backoff, delay only" % an[0])
                if "timeout" in a and secs(a["timeout"]) is None:
                    bad("action %s: timeout must be a duration like 1h" % an[0])
            for t in s.get("transitions", []):
                c = t.get("conditions", {}) if isinstance(t, dict) else None
                if not isinstance(t, dict) or set(t) - {"state_name", "conditions"} or not isinstance(c, dict) or set(c) - set(L["condition_keys"]):
                    bad("a transition takes state_name and conditions over %s only" % L["condition_keys"])
        names = {s["name"] for s in pol.get("states", [])}
        if pol.get("default_state") not in names or any(t.get("state_name") not in names for s in pol["states"] for t in s.get("transitions", [])):
            bad("default_state / transitions name unknown states")
        for x in pol.get("ism_template", []):
            if not same(x.get("index_patterns"), L["template_patterns"]) or not same(x.get("priority"), L["template_priority"]) or set(x) - {"index_patterns", "priority"}:
                bad("ism_template must be exactly %s priority %s" % (L["template_patterns"], L["template_priority"]))
    elif kind == "ism_add":
        pid = b.get("policy_id") if set(b) == {"policy_id"} else None
        pats = LIMITS["ism"]["attach"].get(pid)
        if not pats or not any(fnmatch.fnmatchcase(obj, p) for p in pats):
            bad("policy %r may only be attached to indices matching %s" % (pid, LIMITS["ism"]["attach"].get(pid)))
    elif kind == "snapshot_repo":
        st = b.get("settings", {})
        if b.get("type") != "fs" or set(b) != {"type", "settings"} or set(st) - {"location", "compress", "max_snapshot_bytes_per_sec"} or not str(st.get("location", "")).startswith("/usr/share/opensearch/snapshots/") or ".." in st.get("location", ""):
            bad("only an fs repository under the snapshots path")


def strict_loss(old, new):
    """mappings add-only: a dropped or retyped field is a loss."""
    for f, d in (old or {}).items():
        if f not in (new or {}):
            return "drops field %s" % f
        n = new[f]
        if "properties" in d or "properties" in n:
            x = strict_loss(d.get("properties"), n.get("properties"))
            if x:
                return x
        if {k: v for k, v in d.items() if k not in ("properties", "dynamic")} != {k: v for k, v in n.items() if k not in ("properties", "dynamic")}:
            return "retypes field %s" % f
    return None


def template_loss(old, new):
    """old / new are the template bodies ({template: {settings, mappings}}); None old = first version."""
    if old is None:
        return None
    ot, nt = old.get("template", {}), new.get("template", {})
    x = strict_loss(ot.get("mappings", {}).get("properties"), nt.get("mappings", {}).get("properties"))
    if x:
        return x
    fo, fn = flat(ot.get("settings", {})), flat(nt.get("settings", {}))
    for k in ("index.number_of_shards", "index.number_of_replicas"):
        if k in fo and (k not in fn or int(fn[k]) < int(fo[k]) or (k.endswith("shards") and int(fn[k]) != int(fo[k]))):
            return "lowers or changes %s" % k
    if "index.auto_expand_replicas" in fo and (fn.get("index.auto_expand_replicas") is None or str(fn["index.auto_expand_replicas"]) < str(fo["index.auto_expand_replicas"])):
        return "lowers or drops index.auto_expand_replicas"
    if old.get("composed_of") and set(old["composed_of"]) - set(new.get("composed_of", [])):
        return "drops a composed component template"
    return None


def ism_loss(old, new):
    """Classified by ACTION: the shortest path to a state holding a delete action must not fall under the pinned minimum nor shorten."""
    nmin = ism_paths(new["policy"])
    if nmin is not None and nmin < LIMITS["ism"]["min_retention_seconds"]:
        return "a delete action is reachable after %ss, under the pinned minimum retention %ss" % (nmin, LIMITS["ism"]["min_retention_seconds"])
    if old is not None:
        omin = ism_paths(old["policy"])
        if omin is not None and nmin is not None and nmin < omin:
            return "shortens retention from %ss to %ss" % (omin, nmin)
    return None


def static_destructive(kind, op):
    """Reasons that need no cluster read."""
    if kind == "aliases":
        for act in op["body"]["actions"]:
            k, v = next(iter(act.items()))
            if k == "remove":
                return "removes alias %s from %s" % (v["alias"], v["index"])
            if v.get("is_write_index") is False:
                return "moves is_write_index away from %s" % v["index"]
    return None


def write_claims(kind, obj, op):
    """[(alias, concrete index)] this op makes the WRITE index of an alias."""
    b = op.get("body") or {}
    if kind == "create_index":
        return [(a, obj) for a, v in (b.get("aliases") or {}).items() if (v or {}).get("is_write_index") is True]
    if kind == "aliases":
        return [(v["alias"], v["index"]) for a in b["actions"] for k, v in a.items() if k == "add" and v.get("is_write_index") is True]
    return []


def touched(kind, obj, op):
    """The object a destructive guard must name."""
    if kind in ("delete_index", "add_mapping", "update_settings"):
        return obj
    if kind == "reindex":
        return op["body"]["dest"]["index"]
    if kind == "aliases":
        return next(iter(op["body"]["actions"][0].values()))["alias"]
    return LIMITS["guard_alias"]
