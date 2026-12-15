#!/usr/bin/env bash
# cassandra-check.sh - hermetic static gate for the Apache Cassandra module (bash + python3 only; no docker, no network).
#   cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. Every check PARSES (a strict YAML subset, the CQL token stream
# of bootstrap/cqlclass.py) and enforces an ALLOWLIST that fails closed. Rules:
#   (--batch FILE: lines "ROOT<TAB>MANIFEST<TAB>ONLY", one process checks them all: the selftest's speed path)
#   MODULE-JSON (with --manifest only: the assembler never ships module.json), REPO-YAML (an assembled repo's repo.yaml lists this unit), MISSING, TABLE, TREE, IMAGE-PIN, COMPOSE, CONF, CLASSIFIER, ROLE,
#   MIGRATION, MIGRATION-LINT, QUERY, OBS, SECRETS, SHELL, DOCS, PIN. PIN: every file that is infrastructure (compose, engine yaml, bootstrap, gates, alert rules, the live
#   and selftest scripts) is pinned by content in the PINS block below and the file set is closed; `--repin` prints what moved and rewrites the block.
# One settings table (conf/settings.table) feeds this check AND the live read-back; one classifier file (bootstrap/cqlclass.py) feeds this check
# AND the migration runner; grants.table / denials.table / settings.table are pinned by checksum as a whole.
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd); MANIFEST=0; ONLY=""; BATCH=""
while [ "$#" -gt 0 ]; do case $1 in
  --root) [ "$#" -ge 2 ] || { echo "usage: cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2;;
  --manifest) MANIFEST=1; shift;;
  --only) [ "$#" -ge 2 ] || exit 2; ONLY=$2; shift 2;;
  --repin) ONLY=__repin__; shift;;
  --witness) ONLY=__witness__; shift;;
  --batch) [ "$#" -ge 2 ] || exit 2; BATCH=$2; shift 2;;
  *) echo "usage: cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2;;
esac; done
[ -n "${ONLY:-}" ] || true
export CASS_SELF="$0"
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "$BATCH" ] || PYARGS=(--batch "$BATCH")
exec python3 -I - ${PYARGS[@]+"${PYARGS[@]}"} <<'PY'
import sys
def _main(R, MANIFEST, ONLY):
    import json, os, re, hashlib, importlib.util, datetime
    class YErr(Exception): pass
    def ycut(line):
        q = None
        for i, ch in enumerate(line):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == "#" and (i == 0 or line[i-1] in " \t"): return line[:i]
        return line
    def yscalar(t):
        t = t.strip()
        if t[:1] == '"':
            if len(t) < 2 or t[-1] != '"': raise YErr("bad double quote: " + t)
            return re.sub(r'\\(["\\])', r"\1", t[1:-1])
        if t[:1] == "'":
            if len(t) < 2 or t[-1] != "'": raise YErr("bad single quote: " + t)
            return t[1:-1].replace("''", "'")
        if t == "" or t[0] in "&*!|>%@`" or " #" in t: raise YErr("unsupported scalar: " + t)
        if t in ("true", "false"): return t == "true"
        if t in ("null", "~"): return None
        if re.fullmatch(r"-?\d+", t): return int(t)
        if re.fullmatch(r"-?\d+\.\d+", t): return float(t)
        return t
    def yflow(s, i, key=False):
        while i < len(s) and s[i] == " ": i += 1
        if i >= len(s): raise YErr("unexpected end of flow value")
        c = s[i]
        if c == "[":
            i += 1; out = []
            while True:
                while s[i] == " ": i += 1
                if s[i] == "]": return out, i + 1
                v, i = yflow(s, i); out.append(v)
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "]": raise YErr("bad flow list")
        if c == "{":
            i += 1; out = {}
            while True:
                while s[i] == " ": i += 1
                if s[i] == "}": return out, i + 1
                k, i = yflow(s, i, True)
                while s[i] == " ": i += 1
                if s[i] != ":": raise YErr("bad flow map")
                v, i = yflow(s, i + 1); out[k] = v
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "}": raise YErr("bad flow map")
        if c in "\"'":
            j = i + 1
            while j < len(s) and s[j] != c:
                j += 2 if (c == '"' and s[j] == "\\") else 1
            return yscalar(s[i:j+1]), j + 1
        j = i
        while j < len(s) and s[j] not in ",]}" and not (key and s[j] == ":"): j += 1
        return yscalar(s[i:j]), j
    def yvalue(rest):
        if rest[0] in "[{":
            v, i = yflow(rest, 0)
            if rest[i:].strip(): raise YErr("trailing text after flow value: " + rest)
            return v
        return yscalar(rest)
    def ykv(c):
        q = None
        for i, ch in enumerate(c):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == ":" and (i + 1 == len(c) or c[i+1] == " "): return yscalar(c[:i]), c[i+1:].strip()
        return None
    def ymap(L, i, ind):
        d = {}
        while i < len(L) and L[i][0] == ind:
            c = L[i][1]
            if c.startswith("- ") or c == "-": raise YErr("list item inside a mapping: " + c)
            kv = ykv(c)
            if not kv: raise YErr("not a key: value line: " + c)
            k, rest = kv
            if k in d: raise YErr("duplicate key " + str(k))
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                elif i + 1 < len(L) and L[i+1][0] == ind and L[i+1][1].startswith("- "): v, i = yseq(L, i + 1, ind)
                else: v = None; i += 1
            else: v = yvalue(rest); i += 1
            d[k] = v
        if i < len(L) and L[i][0] > ind: raise YErr("bad indentation near: " + L[i][1])
        return d, i
    def yseq(L, i, ind):
        out = []
        while i < len(L) and L[i][0] == ind and (L[i][1].startswith("- ") or L[i][1] == "-"):
            rest = L[i][1][1:].strip()
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                else: v = None; i += 1
            elif rest[0] not in "\"'[{" and ykv(rest):
                L[i] = (ind + 2, rest); v, i = ymap(L, i, ind + 2)
            else: v = yvalue(rest); i += 1
            out.append(v)
        return out, i
    def yblock(L, i, ind):
        return yseq(L, i, ind) if (L[i][1].startswith("- ") or L[i][1] == "-") else ymap(L, i, ind)
    def yaml_load(text):
        L = []
        for raw in text.split("\n"):
            c = ycut(raw).rstrip()
            if not c.strip(): continue
            lead = c[:len(c) - len(c.lstrip())]
            if "\t" in lead: raise YErr("tab indentation")
            if c.strip() in ("---", "..."): raise YErr("document markers are outside the subset")
            L.append((len(lead), c.strip()))
        if not L: return {}
        v, i = yblock(L, 0, L[0][0])
        if i != len(L): raise YErr("unparsed lines from: " + L[i][1])
        return v
    def ystrings(v):
        if isinstance(v, str): yield v
        elif isinstance(v, dict):
            for k, x in v.items(): yield from ystrings(x)
        elif isinstance(v, list):
            for x in v: yield from ystrings(x)

    U = R + "/cassandra"; O = U + "/observability"
    fails = []
    def fail(rule, msg):
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rel(p): return p[len(R)+1:]
    def rd(p):
        try: return open(p, encoding="utf-8", errors="replace").read()
        except OSError: fail("MISSING", rel(p)); return ""
    def table(p, n):
        rows = []
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#"):
                c = [x.strip() for x in l.split("|", n - 1)]
                if len(c) != n: fail("TABLE", "%s: a row needs %d columns: %s" % (rel(p), n, l))
                else: rows.append(c)
        return rows
    def pin(p):
        return hashlib.sha256("\n".join(" ".join(l.split()) for l in rd(p).splitlines() if l.strip() and not l.lstrip().startswith("#")).encode()).hexdigest()
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    def ylo(p, rule="CONF"):
        try: return yaml_load(rd(p))
        except YErr as e: fail(rule, "%s: %s" % (rel(p), e)); return {}
    sys.dont_write_bytecode = True
    def load(name, path):
        try:
            sp = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
        except Exception as e:
            fail("MISSING", "cannot load %s: %r" % (rel(path), e)); return None
    SETTINGS_SHA = "9108b21a90c6eb37798d4704167f14967692f3308ce57a3162872486c5d02b76"; DENIALS_SHA = "527e99bfe2c5f0f4e3e0582fa59857dca097c9b1b79f1be022409b762546cb51"
    REQUIRED = ["cassandra/.gitignore", "cassandra/CLIENT.md", "cassandra/Makefile", "cassandra/README.md", "cassandra/compose.yml", "cassandra/compose.observability.yml",
      "cassandra/image.lock", "cassandra/conf/cassandra.yaml", "cassandra/conf/settings.table", "cassandra/conf/grants.table", "cassandra/conf/denials.table",
      "cassandra/conf/jmx_exporter.yml", "cassandra/conf/jmxremote.access", "cassandra/bootstrap/cqlclass.py", "cassandra/bootstrap/migrate.sh", "cassandra/bootstrap/10-roles.cql",
      "cassandra/bootstrap/20-drop-default.cql", "cassandra/gates/query_check.py", "cassandra/gates/migration_lint.py", "cassandra/gates/classifier.cases", "cassandra/observability/RUNBOOK.md",
      "cassandra/observability/required-metrics.txt", "cassandra/observability/image.lock", "cassandra/observability/alerts/cassandra.rules.yml",
      "cassandra/observability/alerts/cassandra.rules.test.yml", "cassandra/schemas/indexes.json", "scripts/cassandra-check.sh", "scripts/cassandra-live.sh",
      "scripts/tests/cassandra-selftest.sh", "scripts/tests/cassandra-live-mutants.sh", "scripts/tests/cassandra-neuter.sh"]
    for f in REQUIRED:
        if not os.path.isfile(R + "/" + f): fail("MISSING", f)

    # ---------- MODULE-JSON (only with --manifest: the assembler never ships module.json) ----------
    if MANIFEST:
        try: mj = json.loads(rd(R + "/module.json"))
        except ValueError as e: mj = {}; fail("MODULE-JSON", "not JSON: %s" % e)
        want = {"id": "db-cassandra", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
                "placement": {"cassandra/**": "root", "scripts/**": "root"},
                "units": [{"id": "cassandra", "kind": "database", "language": "cassandra", "path": "cassandra"}]}
        if mj != want: fail("MODULE-JSON", "module.json differs from the contract (id, unit_kind, placement, one unit: kind database, language cassandra, path cassandra)")
        if os.path.basename(R) != "db-cassandra" and "SELFTEST" not in os.environ: pass
    if os.path.isfile(R + "/repo.yaml"):   # an assembled monorepo: its inventory must list THIS unit (flow or block style, any key order)
        units_, cur_ = [], None
        for ln_ in rd(R + "/repo.yaml").splitlines():
            ln_ = re.sub(r"\s+#.*$", "", ln_).rstrip()
            fm_ = re.match(r"^\s*-\s*\{(.*)\}$", ln_)
            if fm_: units_.append(dict((k_.strip(), v_.strip().strip("\"'")) for k_, v_ in (kv_.split(":", 1) for kv_ in fm_.group(1).split(",") if ":" in kv_))); cur_ = None; continue
            bm_ = re.match(r"^\s*-\s+(\w+):\s*(.*)$", ln_)
            if bm_: cur_ = {bm_.group(1): bm_.group(2).strip().strip("\"'")}; units_.append(cur_); continue
            km_ = re.match(r"^\s+(\w+):\s*(.*)$", ln_)
            if km_ and cur_ is not None: cur_[km_.group(1)] = km_.group(2).strip().strip("\"'")
            elif ln_ and not ln_.startswith(" "): cur_ = None
        if {"id": "cassandra", "kind": "database", "language": "cassandra", "path": "cassandra"} not in [{k_: u_.get(k_) for k_ in ("id", "kind", "language", "path")} for u_ in units_]:
            fail("REPO-YAML", "repo.yaml has no unit database/database/cassandra path cassandra")

    # ---------- TREE: the unit's directory listing is an allowlist ----------
    TR = {"": (r"^(\.gitignore|CLIENT\.md|Makefile|README\.md|compose\.yml|compose\.observability\.yml|image\.lock)$", {"backups", "bootstrap", "conf", "gates", "migrations", "observability", "queries", "schemas", "secrets"}),
      "backups": (r"^(\.gitignore|README\.md)$", set()),
      "bootstrap": (r"^(10-roles\.cql|15-rotate\.cql|20-drop-default\.cql|alter-probe\.sh|backup\.sh|cqlclass\.py|dc\.sh|entrypoint\.sh|healthcheck\.sh|init\.sh|lib\.sh|migrate\.sh|probe\.sh|readback\.sh|seed\.sh|tls-init\.sh|trace-queries\.sh)$", set()),
      "conf": (r"^(cassandra\.yaml|denials\.table|grants\.table|jmx_exporter\.yml|jmxremote\.access|settings\.table)$", set()),
      "gates": (r"^(query_check\.py|migration_lint\.py|classifier\.cases)$", {"negative"}), "gates/negative": (r"^[a-z_]+\.cql$", set()),
      "migrations": (r"^(\d{4}_[a-z0-9_]+\.cql|README\.md)$", {"destructive"}), "migrations/destructive": (r"^(README\.md|[a-z0-9_]+\.cql)$", set()),
      "observability": (r"^(RUNBOOK\.md|image\.lock|required-metrics\.txt|external-metrics\.txt)$", {"alerts"}),
      "observability/alerts": (r"^cassandra\.rules(\.test)?\.yml$", set()),
      "queries": (r"^[a-z_]+\.cql$", set()), "schemas": (r"^indexes\.json$", set()),
      "secrets": (r"^(\.gitignore|README\.md|cassandra_[a-z0-9_]+(\.example)?)$", {"roles"}), "secrets/roles": (r"^(\.gitignore|README\.md|cassandra_[a-z0-9_]+_password(\.example)?)$", set())}
    for dp, dn, fn in os.walk(U):
        rp = os.path.relpath(dp, U); rp = "" if rp == "." else rp
        if rp not in TR: fail("TREE", "unexpected directory %s" % rp); continue
        rx, dirs = TR[rp]
        for d in dn:
            if d not in dirs: fail("TREE", "unexpected directory %s/%s" % (rp, d))
            if os.path.islink(os.path.join(dp, d)): fail("TREE", "symlink %s/%s" % (rp, d))
        for f in fn:
            if os.path.islink(os.path.join(dp, f)): fail("TREE", "symlink %s/%s" % (rp, f))
            if not re.match(rx, f): fail("TREE", "unexpected file %s/%s (compose and the engine read every file they find; the listing is an allowlist)" % (rp, f))

    # ---------- PIN: infrastructure files are pinned BY CONTENT; the parsers below judge only what a user of the unit edits ----------
    # PINS-BEGIN
    PINS_TXT = '''
c87e04255b4eab74c7c4a34740ae8f569d687726c16300995261695daeda7939  cassandra/Makefile
d85460c297adfa7e140ff275dd02558a0cdeca4777f8a2d1e5e95feea658c0da  cassandra/bootstrap/15-rotate.cql
b0a6f50c09140374f5223c8fb51f8027bc73456ddf6b013219be3db39eeea8f5  cassandra/bootstrap/20-drop-default.cql
26cd10b6a3d0e8044f5fb97a2112b015f0f9a66b71df019b87b8cdad1c2c9c91  cassandra/bootstrap/alter-probe.sh
1d2c86ae66fb361b0f0e27d7be0914d0bbeda8a9696c6abb92b3256156b9b957  cassandra/bootstrap/backup.sh
cef1fa10dee9a57c5c92f0c0052d42d89d203cea5beb4b064f10155e3a3feca2  cassandra/bootstrap/cqlclass.py
8ee0d518564a602ef53c8c3c9a80f18fc9395f858bf37e6bc21b72388e9c52b1  cassandra/bootstrap/dc.sh
cf52a6c7625cae364e802b31e660845a097442cb2dd782b3c4c3fd21c355c3fe  cassandra/bootstrap/entrypoint.sh
601f81c5891667d5a7251efbfc6be612a641c77ba37d890a99b50359623d30b4  cassandra/bootstrap/healthcheck.sh
d21c2fc90f129403941ad17a69ad2c6bd57142d92ec45374b3efb4eb4a1994ed  cassandra/bootstrap/init.sh
a9fb4c75c0d92131c043eeaaeaac126152c5bedf149b52bd74c14fa4d47ad024  cassandra/bootstrap/lib.sh
428c140582b94fd060564a3ebfd32eb4c9d5574c2882e74f1041096f740b4d88  cassandra/bootstrap/migrate.sh
dd5ad6bbd10803f09f88d3e8509f2f9ec00b88699718fa855a93b5d52b09d5da  cassandra/bootstrap/probe.sh
cd7f8cd98352879e364851d7d29fa09724acbf2373cb297ce2bd134c5a17fb5b  cassandra/bootstrap/readback.sh
8289870fcf95dab109a2c788c28bb925cbba9342a3cfc83071db2b16c1c8f9a2  cassandra/bootstrap/seed.sh
a2b1fc011cb9a5087fd93d3fc89a1505e7e46c13a0cfd7e172a61a6dd7915937  cassandra/bootstrap/tls-init.sh
bf7220dcb4d850a54efe18a3a46c899f9a5493cf13c23b7f75d7f40bde65f5b4  cassandra/bootstrap/trace-queries.sh
29de9533dde771d578d567bea6ffe5c811dfb399044b581a82efc3140416f8a6  cassandra/compose.observability.yml
7917af93243630e6ca1fa6b22170a390929e261bfd816c232e85abbecd26790d  cassandra/compose.yml
b36432c88426abb120c508992d2080aaa087bbe5d2ac67632f591075354e656e  cassandra/conf/cassandra.yaml
130ad45d96e0cb053ced5f86f54f4e7c433254cbd6089c2ebd41e0776f874717  cassandra/conf/jmx_exporter.yml
466dc5988867aa0fd23dee0c87c7f6867d16efe62277c81b739457e69c91193d  cassandra/conf/jmxremote.access
9d775ec8fed085a1cb10772535577d51868966607efdafcbb6fb25ee0e063389  cassandra/gates/classifier.cases
b123837647c4a247898d5b29cc9c9502623267a2f8bad03c41b4252da096779e  cassandra/gates/migration_lint.py
b8c3ad1c7fcda49b0f234f4d9fdaf035489866d89122ee069a4af309d993f7d0  cassandra/gates/query_check.py
7dc215f8223249f6b3704ca9bc575f7dc6001135a81053a58f564cae3bf9ca55  cassandra/image.lock
0dc0e7ed9e493076bc4e33c1e53292a104d57fc4e4768d0767131649c2981e49  cassandra/observability/alerts/cassandra.rules.test.yml
1972bbb807bf7fc6d0a22ddeca5e8ef219b4bf3af4ad9881d9ab0da8013d3652  cassandra/observability/alerts/cassandra.rules.yml
d600f200e8995ae25581021bc962074845766ffa0c36fdb1aec42553fbab3f2d  cassandra/observability/external-metrics.txt
6f862472c498eb10254c243def361786bf302b98f3b18495ff035c2bda5a5441  cassandra/observability/image.lock
3d57c92aa79764e70dd5e63a9dbad7b05a3ec999b1f18362ec975d523d3bcfbe  cassandra/observability/required-metrics.txt
4043614587db42f09e072b72ae5c3b3a8b5036bc0b7ec2fe248e66b3a165a1fe  scripts/cassandra-live.sh
72a62795c915eb89758917e0e8e2fde66fef0dd5efed70ca71476497258f0d7d  scripts/tests/cassandra-live-mutants.sh
f866d21a3f0d92a35d8be326fbd988e4231cfd897d26c21cbb81e4003b2d5ed0  scripts/tests/cassandra-neuter.sh
'''
    PINS = {l.split()[1]: l.split()[0] for l in PINS_TXT.splitlines() if l.strip()}
    # PINS-END
    PIN_SPECS = [("cassandra", r"^(Makefile|compose\.yml|compose\.observability\.yml|image\.lock)$"), ("cassandra/conf", r"^(cassandra\.yaml|jmx_exporter\.yml|jmxremote\.access)$"),
      ("cassandra/bootstrap", r"^(?!10-roles\.cql$).*$"), ("cassandra/gates", r"^(query_check\.py|migration_lint\.py|classifier\.cases)$"),
      ("cassandra/observability", r"^(image\.lock|required-metrics\.txt|external-metrics\.txt)$"), ("cassandra/observability/alerts", r"^.*$"),
      ("scripts", r"^(?!cassandra-check\.sh$)cassandra-.*$"), ("scripts/tests", r"^(?!cassandra-selftest\.sh$)cassandra-.*$")]   # scripts/tests: only THIS module's files (an assembled repo shares it with other units)
    cur = {}
    for d_, rx_ in PIN_SPECS:
        if os.path.isdir(R + "/" + d_):
            for f_ in sorted(os.listdir(R + "/" + d_)):
                if os.path.isfile(R + "/" + d_ + "/" + f_) and re.match(rx_, f_): cur[d_ + "/" + f_] = hashlib.sha256(open(R + "/" + d_ + "/" + f_, "rb").read()).hexdigest()
    if ONLY == "__repin__":
        for k_ in sorted(set(cur) | set(PINS)):
            if cur.get(k_) != PINS.get(k_): print("moved %s: %s -> %s" % (k_, (PINS.get(k_) or "-")[:12], (cur.get(k_) or "-")[:12]))
        me = os.environ["CASS_SELF"]; t_ = open(me, encoding="utf-8").read()
        for nm_, fl_ in (("SETTINGS_SHA", "settings"), ("DENIALS_SHA", "denials")):
            new_ = pin(U + "/conf/%s.table" % fl_); old_ = re.search(nm_ + r' = "([0-9a-f]{64})"', t_).group(1)
            if new_ != old_: print("moved conf/%s.table (%s): %s -> %s" % (fl_, nm_, old_[:12], new_[:12])); t_ = t_.replace(old_, new_)
        a_ = t_.index("    # PINS-BEGIN\n") + len("    # PINS-BEGIN\n"); b_ = t_.index("    # PINS-END")
        open(me, "w", encoding="utf-8").write(t_[:a_] + "    PINS_TXT = '''\n" + "".join("%s  %s\n" % (v_, k_) for k_, v_ in sorted(cur.items())) + "'''\n    PINS = {l.split()[1]: l.split()[0] for l in PINS_TXT.splitlines() if l.strip()}\n" + t_[b_:])
        print("repinned %d files" % len(cur)); sys.exit(0)
    if ONLY == "__witness__":
        print(hashlib.sha256((PINS_TXT + SETTINGS_SHA + DENIALS_SHA).encode()).hexdigest()); sys.exit(0)
    for k_ in sorted(set(cur) | set(PINS)):
        if k_ not in PINS: fail("PIN", "%s is not pinned (the file set is closed: pin it with --repin or remove it)" % k_)
        elif k_ not in cur: fail("PIN", "%s is pinned but absent" % k_)
        elif cur[k_] != PINS[k_]: fail("PIN", "%s differs from its pinned checksum (infrastructure, not a user edit: review the change, then run scripts/cassandra-check.sh --repin)" % k_)
    TRS = {"scripts": (r"^(cassandra-check\.sh|cassandra-live\.sh)$", {"tests"}), "scripts/tests": (r"^(cassandra-selftest\.sh|cassandra-neuter\.sh|cassandra-live-mutants\.sh)$", set())}
    if MANIFEST:   # scripts/ is shared with other units in an assembled repo (monorepo-root ships its own); the pins and the script list still cover THIS module's files there
        for dp, dn, fn in os.walk(R + "/scripts"):
            rp = os.path.relpath(dp, R)
            if rp not in TRS: fail("TREE", "unexpected directory %s" % rp); continue
            for d in dn:
                if d not in TRS[rp][1]: fail("TREE", "unexpected directory %s/%s" % (rp, d))
            for f in fn:
                if not re.match(TRS[rp][0], f): fail("TREE", "unexpected file %s/%s (scripts/ is a closed set too)" % (rp, f))

    # ---------- IMAGE-PIN ----------
    lk = lock(U + "/image.lock"); olk = lock(O + "/image.lock")
    for L, keys, nm in ((lk, ("cassandra",), "image.lock"), (olk, ("exporter", "prometheus"), "observability/image.lock")):
        for k in keys:
            t, d = L.get(k + ".tag", ""), L.get(k + ".digest", "")
            if not re.match(r"^sha256:[0-9a-f]{64}$", d): fail("IMAGE-PIN", "%s %s.digest is not an index digest" % (nm, k))
            if not t or (t == "latest" and k == "cassandra") or not re.match(r"^[A-Za-z0-9._-]+$", t): fail("IMAGE-PIN", "%s %s.tag %r is not a pinned tag" % (nm, k, t))
        v = L.get("verified_utc", "")
        try:
            age = (datetime.date.today() - datetime.date.fromisoformat(v)).days
            if age > 365: fail("IMAGE-PIN", "%s verified_utc is %d days old (> 365)" % (nm, age))
        except ValueError: fail("IMAGE-PIN", "%s verified_utc missing or not a date" % nm)
    if not re.match(r"^5\.\d+\.\d+$", lk.get("cassandra.tag", "")): fail("IMAGE-PIN", "cassandra.tag must be a 5.x.y patch release")
    if lk.get("cassandra.image") != "cassandra": fail("IMAGE-PIN", "cassandra.image must be the official `cassandra` image")
    mk = rd(U + "/Makefile")
    if "observability/image.lock" not in mk or "cassandra-check.sh" not in mk or "cassandra-selftest.sh" not in mk or "test rules" not in mk: fail("IMAGE-PIN", "Makefile must read observability/image.lock and run the check, the selftest and promtool test rules")

    # ---------- COMPOSE: parse, then allowlist every key ----------
    def mem_mb(v):
        m = re.match(r"^(\d+)([mMgG])$", str(v))
        return int(m.group(1)) * (1024 if m.group(2) in "gG" else 1) if m else None
    SVC_KEYS = {"image", "user", "entrypoint", "command", "environment", "ports", "volumes", "tmpfs", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "memswap_limit", "pids_limit", "healthcheck", "secrets", "profiles", "network_mode", "depends_on"}
    ENV_OK = {"MAX_HEAP_SIZE", "HEAP_NEWSIZE", "HOME", "CASSANDRA_LOG_DIR", "CQL_HISTORY", "SSL_CERTFILE"}
    MOUNT_OK = {"${CASSANDRA_SECRETS_DIR:-./secrets}/roles:/run/role-secrets:ro", "./bootstrap/entrypoint.sh:/bootstrap/entrypoint.sh:ro", "./bootstrap/healthcheck.sh:/bootstrap/healthcheck.sh:ro", "./conf/cassandra.yaml:/conf/cassandra.yaml:ro", "./conf/jmxremote.access:/conf/jmxremote.access:ro",
      "./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro", "./schemas:/schemas:ro", "./queries:/queries:ro", "./observability:/obs:ro", "./conf:/conf:ro", "cassandra-data:/var/lib/cassandra", "${CASSANDRA_BACKUP_DIR:-./backups}:/backups"}
    IMG = re.compile(r"^([a-z0-9./_-]+):([A-Za-z0-9._-]+)@(sha256:[0-9a-f]{64})$")
    secrets_used = set(); heap = None; cass_mem = None
    for fn_, expect in (("compose.yml", {"cassandra", "tools"}), ("compose.observability.yml", {"exporter"})):
        cp = U + "/" + fn_; cy = ylo(cp, "COMPOSE")
        if not isinstance(cy, dict): continue
        for k in cy:
            if k not in ("services", "volumes", "secrets"): fail("COMPOSE", "%s: top-level key %r is outside the allowlist (include/extends/networks/configs are refused)" % (fn_, k))
        svcs = cy.get("services") or {}
        if set(svcs) != expect: fail("COMPOSE", "%s: services %s, expected exactly %s" % (fn_, sorted(svcs), sorted(expect)))
        for sn, sv in svcs.items():
            if not isinstance(sv, dict): fail("COMPOSE", "%s: service %s is not a map" % (fn_, sn)); continue
            for k in sv:
                if k not in SVC_KEYS: fail("COMPOSE", "%s: %s: key %r is outside the allowlist" % (fn_, sn, k))
            m = IMG.match(str(sv.get("image", "")))
            want_lock = lk if sn in ("cassandra", "tools") else olk
            key = "cassandra" if sn in ("cassandra", "tools") else "exporter"
            if not m or m.group(3) != want_lock.get(key + ".digest") or m.group(2) != want_lock.get(key + ".tag") or m.group(1) != want_lock.get(key + ".image"):
                fail("IMAGE-PIN", "%s: %s image %r must equal the lock (%s:%s@%s)" % (fn_, sn, sv.get("image"), want_lock.get(key + ".image"), want_lock.get(key + ".tag"), want_lock.get(key + ".digest")))
            u = str(sv.get("user", ""))
            if not re.match(r"^\d+:\d+$", u) or u.split(":")[0] == "0" or u.split(":")[1] == "0": fail("COMPOSE", "%s: %s must run as a numeric non-root user (got %r)" % (fn_, sn, u))
            if sv.get("read_only") is not True: fail("COMPOSE", "%s: %s needs read_only: true" % (fn_, sn))
            if sv.get("cap_drop") != ["ALL"]: fail("COMPOSE", "%s: %s needs cap_drop: [ALL]" % (fn_, sn))
            if "no-new-privileges:true" not in (sv.get("security_opt") or []): fail("COMPOSE", "%s: %s needs no-new-privileges:true" % (fn_, sn))
            for lim in ("mem_limit", "cpus", "pids_limit"):
                if lim not in sv: fail("COMPOSE", "%s: %s has no %s" % (fn_, sn, lim))
            nm = sv.get("network_mode")
            if nm is not None and nm != "service:cassandra": fail("COMPOSE", "%s: %s network_mode %r (only service:cassandra: JMX stays inside the namespace)" % (fn_, sn, nm))
            if sn != "cassandra" and nm != "service:cassandra": fail("COMPOSE", "%s: %s must share the database's network namespace" % (fn_, sn))
            for p in sv.get("ports") or []:
                if not isinstance(p, str) or not re.match(r"^127\.0\.0\.1:(\$\{CASSANDRA_PORT:-9042\}|\d+):9042$", p): fail("COMPOSE", "%s: %s publishes %r (only 127.0.0.1 -> 9042; JMX and gossip are never published)" % (fn_, sn, p))
            env = sv.get("environment") or {}
            if not isinstance(env, dict): fail("COMPOSE", "%s: %s environment must be a map" % (fn_, sn)); env = {}
            for k, v in env.items():
                if k not in ENV_OK: fail("COMPOSE", "%s: %s env %s is outside the allowlist %s" % (fn_, sn, k, sorted(ENV_OK)))
            if sn == "cassandra":
                hm_ = re.match(r"^\$\{CASSANDRA_HEAP:-(\d+[MG])\}$", str(env.get("MAX_HEAP_SIZE", ""))); hv_ = os.environ.get("CASSANDRA_HEAP") or (hm_.group(1) if hm_ else "")
                if not hm_: fail("COMPOSE", "MAX_HEAP_SIZE must be ${CASSANDRA_HEAP:-<default>} (a bounded variable, not a literal edit)")
                heap = mem_mb(hv_)
                if heap is None or not (256 <= heap <= 640): fail("COMPOSE", "heap %r outside 256M..640M (the 1536m limit holds heap + memtables + off-heap; 768M was OOM-killed)" % hv_)
                cass_mem = mem_mb(sv.get("mem_limit", ""))
                if "HEAP_NEWSIZE" not in env: fail("COMPOSE", "cassandra: HEAP_NEWSIZE must be explicit")
                hc = sv.get("healthcheck")
                if not isinstance(hc, dict) or not hc.get("test"): fail("COMPOSE", "cassandra needs a healthcheck")
            for v in sv.get("volumes") or []:
                if not isinstance(v, str) or v not in MOUNT_OK: fail("COMPOSE", "%s: %s mount %r is outside the allowlist (long syntax and unlisted sources are refused)" % (fn_, sn, v))
            for s_ in sv.get("secrets") or []: secrets_used.add(s_)
            for st in ystrings(sv):
                if re.search(r"(?i)(passw(or)?d|pwd|secret|token)\s*=\s*\S|\s-p\S|--password", st) and "_password" not in st.split("=")[0]: fail("COMPOSE", "%s: %s: a credential appears in a string: %r" % (fn_, sn, st[:60]))
        for s_, sd in (cy.get("secrets") or {}).items():
            if not isinstance(sd, dict) or set(sd) != {"file"} or not str(sd["file"]).startswith("${CASSANDRA_SECRETS_DIR:-./secrets}/"): fail("COMPOSE", "%s: secret %s must be a file under ${CASSANDRA_SECRETS_DIR:-./secrets}/" % (fn_, s_))
        if fn_ == "compose.yml":
            dv = set((cy.get("volumes") or {}).keys())
            if dv != {"cassandra-data"}: fail("COMPOSE", "named volumes %s" % sorted(dv))
            undefined = secrets_used - set((cy.get("secrets") or {}).keys())
            if undefined: fail("COMPOSE", "secrets used but not defined: %s" % sorted(undefined))
    if heap is None or cass_mem is None or heap * 2 > cass_mem: fail("COMPOSE", "heap (%s MB) must be at most 50%% of the database memory limit (%s MB)" % (heap, cass_mem))

    # ---------- CONF: the allowlist over the PARSED yaml, rows from settings.table ----------
    cy_ = ylo(U + "/conf/cassandra.yaml")
    flat = {}
    def flatten(d, pre=""):
        for k, v in d.items():
            kk = pre + k
            if isinstance(v, dict): flatten(v, kk + ".")
            else: flat[kk] = v
    if isinstance(cy_, dict): flatten(cy_)
    srows = table(U + "/conf/settings.table", 3)
    if pin(U + "/conf/settings.table") != SETTINGS_SHA: fail("CONF", "conf/settings.table differs from its pinned checksum (a row was added, removed or changed; update the pin in the check deliberately)")
    INFRA = {"cluster_name", "num_tokens", "partitioner", "endpoint_snitch", "listen_address", "broadcast_address", "rpc_address", "broadcast_rpc_address", "seed_provider", "data_file_directories", "commitlog_directory",
      "saved_caches_directory", "hints_directory", "cdc_enabled", "commitlog_sync", "commitlog_sync_period", "roles_validity", "permissions_validity", "credentials_validity", "client_encryption_options.accepted_protocols",
      "auto_snapshot", "file_cache_size", "memtable_heap_space", "memtable_offheap_space", "key_cache_size", "counter_cache_size", "networking_cache_size", "concurrent_compactors", "concurrent_reads", "concurrent_writes"}
    allowed = INFRA | {r[0] for r in srows}
    for k in flat:
        if k not in allowed: fail("CONF", "cassandra.yaml key %s is outside the allowlist (thrift, JMX, tracing, anything else must be added deliberately to both this list and settings.table)" % k)
    def nz(v):
        if v is True: return "true"
        if v is False: return "false"
        return str(v)
    for k, want_, where in srows:
        if k not in flat: fail("CONF", "cassandra.yaml does not set %s (settings.table wants %s)"  % (k, want_))
        elif nz(flat[k]) != want_: fail("CONF", "%s is %s, settings.table wants %s" % (k, nz(flat[k]), want_))
    SEC = {"authenticator.class_name": "PasswordAuthenticator", "authorizer.class_name": "CassandraAuthorizer", "role_manager.class_name": "CassandraRoleManager", "network_authorizer.class_name": "CassandraNetworkAuthorizer",
           "client_encryption_options.enabled": "true", "client_encryption_options.optional": "false", "client_encryption_options.protocol": "TLS", "server_encryption_options.internode_encryption": "none", "auto_snapshot": "true"}
    for k_, v_ in SEC.items():   # security-critical values: RULES, independent of the pins (re-pinning a weakened file must stay red)
        if nz(flat.get(k_)) != v_: fail("CONF", "security: %s must be %s (got %s); this is a rule, not a pin" % (k_, v_, nz(flat.get(k_))))
    ap_ = flat.get("client_encryption_options.accepted_protocols")
    if not isinstance(ap_, list) or not ap_ or not set(ap_) <= {"TLSv1.2", "TLSv1.3"}: fail("CONF", "security: client_encryption_options.accepted_protocols must be a non-empty subset of TLSv1.2, TLSv1.3 (got %s)" % (ap_,))
    cs_ = flat.get("client_encryption_options.cipher_suites")
    if cs_ is not None and (not isinstance(cs_, list) or not all(re.match(r"^(TLS_AES_(128|256)_GCM_SHA(256|384)|TLS_CHACHA20_POLY1305_SHA256|TLS_ECDHE_(RSA|ECDSA)_WITH_AES_(128|256)_GCM_SHA(256|384))$", str(c_)) for c_ in cs_)): fail("CONF", "security: cipher_suites must be unset or only AEAD suites (got %s)" % (cs_,))
    if flat.get("listen_address") != "@LISTEN@": fail("CONF", "listen_address must be the @LISTEN@ placeholder")
    ep = rd(U + "/bootstrap/entrypoint.sh")
    for tok in ("LOCAL_JMX=no", "jmxremote.password.file=", "jmxremote.access.file=", "java.rmi.server.hostname=127.0.0.1", "-Dcassandra.config=file://", "chmod 0400", "umask 077", "for u in monitor backup admin"):
        if tok not in ep: fail("CONF", "entrypoint.sh must contain %s (authenticated, loopback-addressed JMX; secrets 0400)" % tok)
    for tok in ("LOCAL_JMX=yes", "authenticate=false", "jmxremote.ssl=false", "-Dcassandra.jmx.local.port"):
        if tok in ep: fail("CONF", "entrypoint.sh must not contain %s" % tok)
    acc = sorted(tuple(l.split()) for l in rd(U + "/conf/jmxremote.access").splitlines() if l.strip() and not l.startswith("#"))
    if acc != [("admin", "readwrite"), ("backup", "readwrite"), ("monitor", "readonly")]: fail("CONF", "jmxremote.access must be exactly monitor readonly, backup readwrite, admin readwrite (got %s)" % acc)

    # ---------- the ONE classifier ----------
    q = load("cqlclass", U + "/bootstrap/cqlclass.py")
    qc = load("query_check", U + "/gates/query_check.py") if q else None
    ms = rd(U + "/bootstrap/migrate.sh")
    if q:
        for tok in ("python3 -I /bootstrap/cqlclass.py", "$CL classify", "$CL model", "$CL split"):
            if tok not in ms: fail("CLASSIFIER", "migrate.sh must run the shared classifier (%s)" % tok)
        if re.search(r"(?i)(\b(drop|truncate)\b.*(grep|\[\[)|(grep|\[\[).*\b(drop|truncate)\b)", re.sub(r"#.*", "", ms)): fail("CLASSIFIER", "migrate.sh carries its own statement filter: the classifier file is the only one")
        cases = []; cur = None
        for l in rd(U + "/gates/classifier.cases").splitlines():
            if l.startswith("#") and cur is None: continue
            m = re.match(r"^(normal|destructive|roles) \| (ok|refuse) \| (.*)$", l)
            if m: cur = [m.group(1), m.group(2), m.group(3)]; cases.append(cur)
            elif cur is not None: cur[2] += "\n" + l
        if len(cases) < 55: fail("CLASSIFIER", "gates/classifier.cases holds %d cases (need >= 55 and both directions)" % len(cases))
        for lane, exp, text in cases:
            try: q.classify_text(text, lane); got = "ok"
            except q.Refuse: got = "refuse"
            if got != exp: fail("CLASSIFIER", "%s lane: expected %s for: %s" % (lane, exp, text.replace("\n", " ")[:90]))

    # ---------- ROLE: the roles lane parsed, compared with grants.table (set equality) ----------
    if q:
        grows = table(U + "/conf/grants.table", 5)
        if len({tuple(r) for r in grows}) != len(grows): fail("ROLE", "conf/grants.table holds a duplicate row (each role/grant is listed once)")
        wantr = {r[0]: (r[1].lower(), r[2].lower()) for r in grows}; wantg = {(r[0], r[3], r[4]) for r in grows if r[3] != "-"}
        haver, haveg, pws, dropped, ks = {}, set(), {}, False, {}
        for bf in sorted(f for f in os.listdir(U + "/bootstrap") if f.endswith(".cql")):
            try: ss = q.classify_text(rd(U + "/bootstrap/" + bf), "roles")
            except q.Refuse as e: fail("ROLE", "bootstrap/%s: %s" % (bf, e)); continue
            for s in ss:
                k = s["kind"]
                if k == "create_role":
                    if s["role"] in haver: fail("ROLE", "role %s is defined twice (a role is created once; a name may not collide with a fixed role such as admin, app_migrator, monitor, backup)" % s["role"])
                    if s["pw"] in pws.values(): fail("ROLE", "role %s shares secret %r with another role (one secret file per role)" % (s["role"], s["pw"]))
                    haver[s["role"]] = (str(s["login"]).lower(), str(s["superuser"]).lower()); pws[s["role"]] = s["pw"]
                    if s["role"] != "admin" and s["dcs"] != ["datacenter1"]: fail("ROLE", "role %s must be limited to ACCESS TO DATACENTERS {'datacenter1'}" % s["role"])
                elif k == "alter_role":
                    if pws.get(s["role"]) not in (None, s["pw"]): fail("ROLE", "rotation of %s uses a different secret than its creation" % s["role"])
                elif k == "grant": haveg.add((s["role"], s["perm"], s["res"]))
                elif k == "drop_default_role": dropped = True
                elif k == "create_keyspace":
                    ks[s["ks"]] = s["dcs"]
                    if s["dcs"] != {"datacenter1": 1}: fail("ROLE", "keyspace %s replication %s: a single node uses {'datacenter1': 1}" % (s["ks"], s["dcs"]))
        try: mdl_ = q.build_model(U + "/migrations")
        except q.Refuse: mdl_ = {}
        for t_ in mdl_: haveg.add(("app_migrator", "ALTER", "<table app.%s>" % t_)); wantg.add(("app_migrator", "ALTER", "<table app.%s>" % t_))   # derived: the runner grants ALTER per table it creates (cqlclass.py split: .post), never keyspace-wide
        LEDGER = {(p_, "<table app_ledger.%s>" % t_) for p_ in ("SELECT", "MODIFY") for t_ in ("schema_migrations", "migration_lock")}
        FIXED = {"app_migrator": {("CREATE", "<keyspace app>"), ("SELECT", "<keyspace app>")} | LEDGER | {("ALTER", "<table app.%s>" % t_) for t_ in mdl_},
                 "monitor": {("SELECT", "<keyspace system_views>")}, "backup": {("SELECT", "<keyspace app>")}}
        for r_, p_, res_ in sorted(wantg | haveg):   # invariants over the grants themselves (not a hash): a new role or table never needs a repin
            ksm_ = re.match(r"^<(?:keyspace|table)\s+[\"']?([^\s.>\"']*)", res_); ksn_ = ksm_.group(1).lower() if ksm_ else ""   # the KEYSPACE part only: app.subsystem_log is an app table
            if (re.search(r"(?i)all\s+(keyspaces|roles|functions)", res_) or ksn_ == "system" or ksn_.startswith("system_")) and (r_, p_, res_) != ("monitor", "SELECT", "<keyspace system_views>"): fail("ROLE", "%s: %s on %s: nothing grants on system* keyspaces, ALL KEYSPACES or ALL ROLES" % (r_, p_, res_))
            if r_ == "admin": fail("ROLE", "admin is a superuser and holds no listed grant")
            elif r_ in FIXED:
                if (p_, res_) not in FIXED[r_]: fail("ROLE", "%s holds %s on %s: outside its fixed set (only admin holds AUTHORIZE or keyspace-level ALTER/DROP/CREATE; monitor reads system_views only)" % (r_, p_, res_))
            elif p_ not in ("SELECT", "MODIFY") or not re.match(r"^<(keyspace app|table app\.[a-z][a-z0-9_]*)>$", res_): fail("ROLE", "application role %s holds %s on %s: only SELECT and MODIFY on keyspace app or named app tables (only admin holds AUTHORIZE or keyspace-level ALTER/DROP/CREATE)" % (r_, p_, res_))
        if haver != wantr: fail("ROLE", "roles created %s differ from conf/grants.table %s" % (sorted(haver.items()), sorted(wantr.items())))
        for g in sorted(wantg - haveg): fail("ROLE", "grant in grants.table but not granted by the CQL: %s" % (g,))
        for g in sorted(haveg - wantg): fail("ROLE", "EXTRA grant in the CQL, not in grants.table: %s" % (g,))
        if [r for r, (l_, s_) in haver.items() if s_ == "true"] != ["admin"]: fail("ROLE", "the only superuser must be admin")
        if not dropped: fail("ROLE", "20-drop-default.cql must DROP ROLE IF EXISTS cassandra (no default superuser left usable)")
        if set(ks) != {"app", "app_ledger"}: fail("ROLE", "keyspaces created %s" % sorted(ks))
        comp = rd(U + "/compose.yml")
        for r_, name in pws.items():
            top_ = os.path.isfile(U + "/secrets/cassandra_%s_password.example" % name); sub_ = os.path.isfile(U + "/secrets/roles/cassandra_%s_password.example" % name)
            if not (top_ or sub_) or (top_ and ("cassandra_%s_password" % name) not in comp): fail("ROLE", "password secret %r of role %s has no example file or compose secret" % (name, r_))
        for dp, dn, fn in os.walk(U):
            for f in fn:
                p = os.path.join(dp, f); rp = os.path.relpath(p, U)
                if rp in ("bootstrap/cqlclass.py", "gates/classifier.cases", "README.md", "observability/RUNBOOK.md", "CLIENT.md", "conf/grants.table", "conf/denials.table") or rp.startswith("secrets/") or rp.startswith("bootstrap/1") or rp.startswith("bootstrap/20"): continue
                if re.search(r"(?im)^[^#\n]*\b(grant|revoke|create\s+role|alter\s+role|drop\s+role)\b", rd(p)) and not rp.endswith(".cql") or (rp.endswith(".cql") and re.search(r"(?i)\b(grant|revoke|create\s+role|alter\s+role|drop\s+role)\b", re.sub(r"--[^\n]*", "", rd(p)))):
                    fail("ROLE", "privilege CQL outside bootstrap/*.cql: %s" % rp)
        dn_ = table(U + "/conf/denials.table", 3)
        if pin(U + "/conf/denials.table") != DENIALS_SHA: fail("ROLE", "conf/denials.table differs from its pinned checksum")
        if len(dn_) < 12: fail("ROLE", "conf/denials.table holds %d rows" % len(dn_))

    # ---------- MIGRATION: the same classifier + schema form rules ----------
    model = {}
    if q:
        try: model = q.build_model(U + "/migrations")
        except q.Refuse as e: fail("MIGRATION", str(e))
        if not model: fail("MIGRATION", "no tables")
        for t, m_ in model.items():
            o_ = m_["opts"]
            if "compaction" not in o_ or "comment" not in o_: fail("MIGRATION", "%s: state the compaction class (with the reason in the comment option)" % t)
            if m_["ck"] and "clustering_order" not in o_: fail("MIGRATION", "%s: a table with clustering columns declares CLUSTERING ORDER BY" % t)
            cls = o_.get("compaction", ("", {}))
            if cls[0] == "TimeWindowCompactionStrategy":
                if "default_time_to_live" not in o_ or not (86400 <= o_["default_time_to_live"] <= 63072000): fail("MIGRATION", "%s: TWCS needs default_time_to_live between 1 day and 2 years (expiry is what lets whole sstables drop)" % t)
                if set(cls[1]) != {"compaction_window_unit", "compaction_window_size"}: fail("MIGRATION", "%s: TWCS needs compaction_window_unit and compaction_window_size" % t)
                if len(m_["pk"]) < 2 or not any(re.search(r"(day|month|week|hour|bucket)", c_) for c_ in m_["pk"]): fail("MIGRATION", "%s: a time-series partition key carries a time bucket column (day/month/week/hour/bucket)" % t)
            if "default_time_to_live" in o_:
                if not (86400 <= o_["default_time_to_live"] <= 63072000): fail("MIGRATION", "%s: default_time_to_live %s outside 1 day..2 years (a tiny TTL silently deletes data)" % (t, o_["default_time_to_live"]))
            elif not any(re.search(r"(?m)^--\s*ttl-reviewed:\s*(?:app\.)?%s\b[^\n]*\n\s*CREATE TABLE (?:IF NOT EXISTS )?app\.%s\b" % (t, t), rd(U + "/migrations/" + f_)) for f_ in sorted(os.listdir(U + "/migrations")) if f_.endswith(".cql")):
                fail("MIGRATION", "%s: no default_time_to_live and no `-- ttl-reviewed: %s <reason>` line directly above its CREATE TABLE (state why the data never expires)" % (t, t))
            if "gc_grace_seconds" in o_ and not (3600 <= o_["gc_grace_seconds"] <= 864000): fail("MIGRATION", "%s: gc_grace_seconds %s outside 3600..864000" % (t, o_["gc_grace_seconds"]))
            if len(m_["pk"]) == 1 and m_["cols"][m_["pk"][0]] in ("boolean", "date", "timestamp") : fail("MIGRATION", "%s: a lone %s partition key is one hot partition" % (t, m_["cols"][m_["pk"][0]]))
        for f in sorted(os.listdir(U + "/migrations/destructive")) if os.path.isdir(U + "/migrations/destructive") else []:
            if f != "README.md":
                try: q.classify_text(rd(U + "/migrations/destructive/" + f), "destructive")
                except q.Refuse as e: fail("MIGRATION", "destructive/%s: %s" % (f, e))

    # ---------- MIGRATION-LINT: gates/migration_lint.py over the shipped migrations (the SAME invocation as `make lint-migrations`, paths relative to the unit) ----------
    ml = load("migration_lint", U + "/gates/migration_lint.py")
    if ml:
        try:
            n_, fs_, su_ = ml.run(U + "/migrations", U + "/schemas/indexes.json")
            for rel_, ln_, r_, m_ in fs_: fail("MIGRATION-LINT", "%s:%d: %s: %s" % (rel_, ln_, r_, m_))
            if su_: fail("MIGRATION-LINT", "%d suppression(s) in the shipped migrations: the shipped set is held at zero" % su_)
        except ml.LintError as e: fail("MIGRATION-LINT", "lint error: %s" % e)

    # ---------- QUERY ----------
    if qc and q:
        lines = []
        try: qc.run(U, False, lines.append)
        except Exception as e: fail("QUERY", "gate crashed: %r" % e)
        for l in lines:
            if l.startswith("FAIL"): fail("QUERY", l[5:])
        if not any(l.startswith("ok negative") for l in lines): fail("QUERY", "no negative fixture ran")
        if sum(1 for l in lines if l.startswith("ok negative")) < 7: fail("QUERY", "fewer than 7 negative fixtures refused")

    # ---------- OBS ----------
    req = {}; ext = {}
    for nm_, dst in (("required-metrics.txt", req), ("external-metrics.txt", ext)):
        for l in rd(O + "/" + nm_).splitlines():
            if l.strip() and not l.startswith("#"):
                a, _, c = l.partition("#"); dst[a.strip()] = c.strip()
    jx = ylo(U + "/conf/jmx_exporter.yml", "OBS"); jnames = set()
    if isinstance(jx, dict):
        if jx.get("hostPort") != "127.0.0.1:7199": fail("OBS", "jmx_exporter.yml hostPort must be 127.0.0.1:7199")
        if "password" in jx or "username" in jx or "ssl" in jx: fail("OBS", "the tracked exporter config holds no login (tls-init appends it to the secret copy)")
        for r_ in jx.get("rules") or []:
            if not isinstance(r_, dict) or r_.get("pattern") in (".*", "(.*)", None) or "name" not in r_: fail("OBS", "every exporter rule is explicit (no catch-all): %r" % (r_,)); continue
            jnames.add(r_["name"])
    alerts = ylo(O + "/alerts/cassandra.rules.yml", "OBS"); tests = ylo(O + "/alerts/cassandra.rules.test.yml", "OBS")
    rb = rd(O + "/RUNBOOK.md"); heads = {re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-") for h in re.findall(r"(?m)^#+\s+(.+?)\s*$", rb)}
    arules = []
    for g in (alerts.get("groups") if isinstance(alerts, dict) else None) or []: arules += g.get("rules") or []
    used = set(); names = set()
    for a in arules:
        n = a.get("alert"); names.add(n); an = a.get("annotations") or {}
        if (a.get("labels") or {}).get("severity") not in ("warning", "critical"): fail("OBS", "%s: severity must be warning or critical" % n)
        for k in ("summary", "description", "runbook"):
            if not an.get(k): fail("OBS", "%s: annotation %s missing" % (n, k))
        if "{{" in str(an): fail("OBS", "%s: annotations carry no templates (the rule test compares them literally)" % n)
        if str(an.get("runbook", "")).split("#")[-1] not in heads: fail("OBS", "%s: runbook anchor %r is not a heading of RUNBOOK.md" % (n, an.get("runbook")))
        for mname in re.findall(r"\b((?:cassandra|jmx)_[a-z0-9_]+)", str(a.get("expr", ""))):
            used.add(mname)
            if mname not in req and mname not in ext: fail("OBS", "%s: metric %s is in neither required-metrics.txt nor external-metrics.txt" % (n, mname))
    for r_, why in req.items():
        if r_ not in used and "dashboard-only" not in why: fail("OBS", "required metric %s is used by no alert and not marked dashboard-only" % r_)
        if not r_.startswith("jmx_") and r_ not in jnames: fail("OBS", "required metric %s has no rule in conf/jmx_exporter.yml" % r_)
    for r_ in jnames:
        if r_ not in req: fail("OBS", "exporter rule %s is not in required-metrics.txt" % r_)
    for r_ in ext:
        if r_ not in used: fail("OBS", "external metric %s is used by no alert" % r_)
    tl = (tests.get("tests") if isinstance(tests, dict) else None) or []
    if isinstance(tests, dict) and "cassandra.rules.yml" not in (tests.get("rule_files") or []): fail("OBS", "the rules test must load cassandra.rules.yml")
    def mins(s):
        m = re.match(r"^(\d+)([smhd])$", str(s)); return int(m.group(1)) * {"s": 1 / 60, "m": 1, "h": 60, "d": 1440}[m.group(2)] if m else 0
    for a in arules:
        n = a.get("alert"); fire = quiet = undecl = 0
        for t in tl:
            for c_ in t.get("alert_rule_test") or []:
                if c_.get("alertname") == n:
                    ex = c_.get("exp_alerts")
                    if ex is None:   # omitted key, bare key, null and ~ all read as [] to the rule tool: the case must be STATED
                        undecl += 1
                    elif ex:
                        fire += 1
                        if mins(c_.get("eval_time")) < mins(a.get("for", "0m")): fail("OBS", "%s: the firing case evaluates before the `for` elapses" % n)
                        if any((e_.get("exp_annotations") or {}) != (a.get("annotations") or {}) for e_ in ex): fail("OBS", "%s: the firing case does not carry the rule's annotations" % n)
                        if any(((e_.get("exp_labels") or {}).get("severity") if isinstance(e_, dict) else None) != (a.get("labels") or {}).get("severity") for e_ in ex): fail("OBS", "%s: a firing exp_alerts entry does not carry the rule's severity in exp_labels" % n)
                    elif ex == []: quiet += 1
        if not fire: fail("OBS", "%s has no FIRING case in cassandra.rules.test.yml (a rules test that never fires proves nothing)" % n)
        if undecl: fail("OBS", "%s: %d alert_rule_test case(s) in cassandra.rules.test.yml with no exp_alerts value: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % (n, undecl))
        if not quiet: fail("OBS", "%s has no quiet case" % n)
    for t in tl:
        for c_ in t.get("alert_rule_test") or []:
            if c_.get("alertname") not in names: fail("OBS", "a test names an alert that does not exist: %s" % c_.get("alertname"))
    for tok in ("tombstone", "partition", "compaction", "dropped", "hints", "gc", "disk", "schema disagreement", "read repair"):
        if tok not in rb.lower(): fail("OBS", "RUNBOOK.md must cover %s" % tok)

    # ---------- SECRETS ----------
    import subprocess
    tracked = None
    try:
        ins = subprocess.run(["git", "-C", U, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True, timeout=10)
        if ins.returncode == 0 and ins.stdout.strip() == "true":
            tracked = subprocess.run(["git", "-C", U, "ls-files", "--", "secrets"], capture_output=True, text=True, timeout=10).stdout.split()
    except Exception: tracked = None
    OKS = re.compile(r"^(\.gitignore|README\.md|[^/]+\.example)$")
    if tracked is not None:   # in a git tree a generated (ignored) secret is legitimate; a TRACKED one is not
        for t_ in tracked:
            if not OKS.match(os.path.basename(t_)): fail("SECRETS", "%s is tracked by git: only *.example, .gitignore and README.md may be committed under secrets/" % t_)
    else:
        for f_ in sorted(os.path.relpath(os.path.join(dp_, g_), U + "/secrets") for dp_, _d, fs_ in os.walk(U + "/secrets") for g_ in fs_):
            if not OKS.match(os.path.basename(f_)): fail("SECRETS", "secrets/%s is not an example file (not a git tree: a real secret cannot be told from a generated one by git)" % f_)
    for pf in sorted(f for f in os.listdir(U + "/secrets") if f.endswith(".example")):
        if rd(U + "/secrets/" + pf).strip() != "PLACEHOLDER-not-a-secret-run-tls-init": fail("SECRETS", "secrets/%s must hold only the placeholder text" % pf)
    ti = rd(U + "/bootstrap/tls-init.sh")
    for tok in ("install -m 0400", "chmod 0700", "umask 077", "openssl rand -hex"):
        if tok not in ti: fail("SECRETS", "tls-init.sh must contain %s" % tok)
    for f in sorted(os.listdir(U + "/bootstrap")):
        if f.endswith(".sh"):
            for i, l in enumerate(rd(U + "/bootstrap/" + f).splitlines(), 1):
                c_ = l.split("#")[0] if not re.search(r"['\"].*#", l) else l
                if re.search(r"(?i)\b(password|passwd|pwd)=\S", c_) or re.search(r"cqlsh[^\n|]*(\s-p\s|\s-u\s|--password|--username)", c_) or re.search(r"nodetool[^\n|]*\s-pw\s", c_):
                    fail("SECRETS", "bootstrap/%s:%d: a password on argv or in the environment: %s" % (f, i, l.strip()[:80]))

    # ---------- SHELL: one compose wrapper, no bypass switch ----------
    for sp in sorted([U + "/bootstrap/" + f for f in os.listdir(U + "/bootstrap") if f.endswith(".sh")] + [R + "/scripts/cassandra-live.sh"]):
        t_ = rd(sp); b = rel(sp)
        if not t_.startswith("#!"): fail("SHELL", "%s: no shebang" % b)
        if not re.search(r"(?m)^set [-+]", t_) and not b.endswith("lib.sh"): fail("SHELL", "%s: no `set` line" % b)
        if re.search(r"\b(SKIP|BYPASS|INSECURE|NO_VERIFY|NOVERIFY|UNSAFE|FORCE|DISABLE)_[A-Z_]*\b|AGENT_GUARD", t_): fail("SHELL", "%s: a bypass environment switch (hand mutants live in scripts/tests/*-live-mutants.sh)" % b)
        if not b.endswith("dc.sh") and re.search(r"docker[ -]compose", re.sub(r"(?m)^\s*#.*$", "", t_)): fail("SHELL", "%s calls docker compose directly: bootstrap/dc.sh is the one wrapper" % b)

    # ---------- DOCS ----------
    rm = rd(U + "/README.md")
    for tok in ("Apache-2.0", "Going to 3+ nodes", "replication factor", "NetworkTopologyStrategy", "consistency", "repair", "seeds", "not transactional", "schema disagreement", "snapshot", "Known limits", "TWCS", "restore", "Guardrails do not bind superusers"):
        if tok.lower() not in rm.lower(): fail("DOCS", "README.md must document %s" % tok)
    print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1 if fails else 0)

import contextlib, io
if sys.argv[1] == "--batch":
    for ln_ in open(sys.argv[2]):
        root_, man_, only_ = ln_.rstrip("\n").split("\t"); buf_ = io.StringIO(); rc_ = 0
        with contextlib.redirect_stdout(buf_):
            try: _main(root_, man_ == "1", only_)
            except SystemExit as e_: rc_ = e_.code
            except Exception as x_: rc_ = 99; print("FAIL CHECK-CRASH: %r" % x_)
        print("### %s %s" % (root_, rc_)); print(buf_.getvalue(), end="")
else:
    _main(sys.argv[1], sys.argv[2] == "1", sys.argv[3])
PY
