#!/usr/bin/env bash
# dynamodb-check.sh - hermetic static gate for the db-dynamodb module. bash + python3 standard library only: no docker, no network.
#   dynamodb-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] [--purity]     (MODULE_DIR holds module.json and dynamodb/)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. --only RULE runs just that rule (the selftest uses it) and the files it reads.
# STRUCTURE. Each rule is a function `rule_<name>(ctx) -> list[str]` over one read-only context (class Ctx): the texts, parsed trees, JSON, file list, lock entries, metric
# lists and alert model are built on first use and then fixed, so a rule that needs only the lock parses nothing else, and no rule can change what the next one reads.
# Copy this file's shape: add a rule = one `@rule("LABEL")` function; add shared data = one `@lazy` property on Ctx. --purity runs every rule three times over one
# context (forward, backward, shuffled) and fails if any rule's findings change with the order: the selftest runs it on the real module and on a wrecked copy.
# THREAT MODEL. This check and the behaviour run's recorder guard against HONEST DRIFT: a pattern silently changed, a Scan slipping into
# application-path code, a test that stops exercising what it declares. They are NOT a sandbox against an author who deliberately evades them.
# WHAT IT READS: python as a syntax tree; JSON with duplicate keys refused; compose and shell with comments stripped. A pattern is tied to a call
# REACHABLE from its test (its own statements, nested functions and module-level helpers it calls by name, lambdas handed to eventually()/expect_error());
# the operation and key condition are read from that call's actual arguments, positional or keyword. Treated as unreachable: a branch behind a constant
# condition (literals, or comparisons / not / and / or of literals), statements after return / raise / break / continue / `assert <constant false>` in
# a block, a block ended by `if <constant true>: return|raise`, the else of a try whose body raises, `while` on a constant false, a function never called,
# a lambda not handed to those two helpers.
# REFUSED: a Scan or PartiQL operation, an operation that is not a string literal, any alias of `call`, eval/exec/compile/getattr/setattr/delattr/
# __import__/globals/locals/vars, __dict__ / __builtins__ / sys.modules, an attribute STORE on the ddb client module (a store on `sys` or `logging` is fine), imports of urllib/http/socket/ssl/
# subprocess/requests/importlib/ctypes/pty/multiprocessing/builtins/asyncio outside ddb.py, os.system/popen/exec*/spawn*/fork*, any touch of the request
# recorder (SENT, begin_test) outside the functions that own it, required shell commands that are not at column 0 or sit under a constant `if`/heredoc.
# A call inside an `assert` does not count (asserts vanish under -O).
# NOT DECIDED / NOT REFUSED: a comprehension over an empty iterable, a condition that depends on run time, process spawning by other routes, an
# aliased `sys` (`import sys as s; s.modules`) or other dynamic attribute tricks, and anything an author who means to evade builds. Run time adds the recorder (ddb.SENT, with the test, operation,
# index and key/condition expressions of every request): the behaviour run fails if an operation outside the allowlist was sent or a declared pattern's
# OWN test never sent its declared operation, index and expression. Nothing here claims anything about the DynamoDB service.
#   HYGIENE       no __pycache__, .pyc, scratch or editor leftover in the tree
#   FILES         the file set is exactly the expected one (closed world): no stray file, no missing file
#   REPO-YAML     (assembled repo) repo.yaml registers this unit as database/dynamodb at path dynamodb
#   MODULE-JSON   (--manifest) module.json declares unit database/database/dynamodb at path dynamodb
#   IMAGE-PIN     image.lock: amazon/dynamodb-local, tag, index digest, fresh verified_utc; compose image == lock, never latest
#   COMPOSE       non-root, read_only, cap_drop ALL, no-new-privileges, cpus/mem/pids limits, healthcheck, no published port off loopback,
#                 no privileged/host network/cap_add, -inMemory and -disableTelemetry, /tmp tmpfs nosuid,nodev,size
#   TABLE         orders.table.json: PK/SK key schema, exactly one GSI whose attributes are defined, TTL, PITR and deletion protection
#                 declared true, billing mode with its decision rule (PROVISIONED needs capacity), 400 KB cap, no date/status partition key
#   ACCESS        patterns.json vs the README table vs the behaviour tests: each pattern's test exists, is tagged with the pattern id and, in the
#                 syntax tree, makes the REAL call (operation, key condition / condition, IndexName, Limit) with literal arguments;
#                 a GSI Query sits inside eventually()/expect_error() (never read-your-writes on an index); GSI patterns never ConsistentRead
#   NO-SCAN       no Scan in any python (a "Scan" string constant, a scan() call, a dynamic operation name) or shell/json file, unless the
#                 line carries `# offline-job: <reason>`; the README states the rule
#   EMULATOR-ONLY ddb.py refuses every endpoint host outside ALLOWED_HOSTS before it connects; the dummy credential is not SigV4
#   IAM           policy JSON: Allow only, no wildcard action or resource, actions within the role's allowlist, Scan only for the offline job
#                 (the migrator alone reaches the <table>_ledger table, and item reads/writes are for that table only)
#                 role, resources exactly the table / index ARN patterns, index ARN only on Query, no Condition block
#   RETRY         (a write retries by what the error proves: a throttle / not-applied error any write; an ambiguous one only with a client token or idempotent=True,
#                 never on a bare ConditionExpression; a cancelled transaction only with at least one named retryable reason; one Budget per call)  retry.py: MAX_ATTEMPTS / BASE_DELAY_S / MAX_DELAY_S / TOTAL_DEADLINE_S are numeric literals inside fixed bounds; RETRYABLE and NEVER_RETRY are
#                 literal, disjoint sets that hold the required codes; call_with_retry loops under the attempt bound, pauses within the deadline and asks
#                 is_retryable AND write_is_retry_safe; the pause is base capped by max (full jitter) and nothing calls time.sleep directly (sleep is injected)
#   BATCH         retry.batch_write_all / batch_get_all loop over UnprocessedItems / UnprocessedKeys and raise when work is left; no other file sends a bare
#                 BatchWriteItem / BatchGetItem (the retry test file is exempt: it drives a scripted fake, never an endpoint)
#   MIGRATIONS    dynamodb/migrations/NNNN_name.json are strict JSON, numbered from 0001 with no gap, with a known action and a `destructive` flag that matches it;
#                 migrate.py: bounded index wait (for ... in range(GSI_WAIT_ATTEMPTS) then raise), the claim carries attribute_not_exists(step_id), the record
#                 carries the claim TOKEN (not a runner name), a conditional-check failure is resolved by a consistent read, the fingerprint covers referenced
#                 files, run() rechecks the claim before the action, releases it on failure, refuses a destructive step under an allow_destructive test, and every ledger write has a ConditionExpression.
#                 These three rules READ TEXT (syntax trees of two files): they keep an honest author honest and decide nothing about rewritten control flow;
#                 what the code does is proven by dynamodb-retry-test.py and dynamodb-migrations-test.py, which the selftest mutates.
#   LIVE          dynamodb-live.sh applies the tables, runs the behaviour, migration, retry and state-probe tests, hardens its client container; the Makefile drives the gates
#   ALERTS PARITY TESTS RUNBOOK PROM-PIN CLOUD   observability/: the alert rules (probe series, the client-metrics contract, and a separate documentation-only file marked NOT RUN HERE),
#                 their promtool tests (a firing and a quiet case each; exp_alerts omitted/bare/null/~ is undeclared), the series lists held equal to probe.py FAMILIES and to what the alerts read,
#                 one RUNBOOK section per alert, the digest-pinned promtool image (no exporter) and the Makefile's promtool lines. The header of the OBSERVABILITY block says what each rule holds.
#   README        required sections: access table markers, proven-on-emulator / true-only-in-service / not-provable-here, alarm list, the alert table (held equal to the rules), probe series, what the observability pass does not prove, licence
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R=$(cd "$(dirname "$0")/.." && pwd)
ONLY=""; MANIFEST=""; PURITY=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) [ "$#" -ge 2 ] || { echo "usage: dynamodb-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] [--purity]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2 ;;
    --manifest) MANIFEST=1; shift ;;
    --purity) PURITY=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: dynamodb-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] [--purity]" >&2; exit 2; }; ONLY=$2; shift 2 ;;
    *) echo "usage: dynamodb-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] [--purity]" >&2; exit 2 ;;
  esac
done
export DYNAMODB_CHECK_ONLY=$ONLY DYNAMODB_CHECK_MANIFEST=$MANIFEST DYNAMODB_CHECK_PURITY=$PURITY
IFS= read -r -d '' SRC <<'PY'
import ast, copy, datetime, io, json, os, random, re, sys, tokenize
from types import MappingProxyType
# One parse per distinct source text and one node list per tree: the rules read the trees and never edit them, so sharing is exact (the key is the source text itself,
# a different byte is a different tree). ast.walk keeps its order; the list is held with its tree so an id is never reused.
_PARSED = {}; _WALKED = {}
_parse_raw = ast.parse
def _parse(src, *a_, **k_):
    if a_ or k_ or not isinstance(src, str): return _parse_raw(src, *a_, **k_)
    t_ = _PARSED.get(src)
    if t_ is None: t_ = _PARSED[src] = _parse_raw(src)
    return t_
_walk_raw = ast.walk
def _walk(node):
    e_ = _WALKED.get(id(node))
    if e_ is None: e_ = _WALKED[id(node)] = (node, list(_walk_raw(node)))
    return iter(e_[1])
ast.parse = _parse; ast.walk = _walk

# ---- the shared, read-only context ---------------------------------------------------------------------------------------------------------------------
# Every rule below is `rule_<name>(ctx) -> list[str]` (the wrapper that `@rule` adds hands the body a `fail(msg)` that prefixes the rule's own label). A rule reads the
# context and returns its findings; it assigns nothing the next rule can see. What the context holds is built on first use and then fixed: texts are `str`, the file set is
# a tuple, the metric lists are read-only mappings, JSON comes back as a fresh copy on every read (a rule that edits its copy edits nothing shared), and a syntax tree is
# shared but only ever read. `--only RULE` therefore parses just the files that rule touches. `purity_check` below runs every rule twice, in two orders, over one context.
RULES = {}
def rule(label):
    def deco(body):
        def run(ctx):
            out = []
            body(ctx, lambda msg: out.append("FAIL %s: %s" % (label, msg)))
            return out
        run.__name__ = body.__name__; run.__doc__ = body.__doc__; RULES[label] = run
        return run
    return deco
class lazy:
    """A context field computed on first read and kept: the only way a Ctx gains an attribute."""
    def __init__(self, fn): self.fn = fn; self.name = fn.__name__
    def __get__(self, obj, cls=None):
        if obj is None: return self
        memo = obj._memo
        if self.name not in memo: memo[self.name] = self.fn(obj)
        return memo[self.name]
def _no_dup_keys(kv):
    d = {}
    for k, v in kv:
        if k in d: raise ValueError("duplicate key %r" % k)
        d[k] = v
    return d
class Ctx:
    def __init__(self, root, manifest):
        for k, v in (("R", root), ("M", root + "/dynamodb"), ("manifest", bool(manifest)), ("_memo", {}), ("_texts", {}), ("_trees", {}), ("_jsons", {})): object.__setattr__(self, k, v)
    def __setattr__(self, k, v): raise AttributeError("the rule context is read-only: %s" % k)
    def rel(self, p): return os.path.relpath(p, self.R)
    def text(self, path):
        """The file's text, "" when it cannot be read (the FILES rule reports that; a rule that reads it just sees nothing)."""
        if path not in self._texts:
            try: self._texts[path] = open(path, encoding="utf-8").read()
            except OSError: self._texts[path] = None
        return self._texts[path] or ""
    def unreadable(self, path): self.text(path); return self._texts[path] is None
    def tree(self, path):
        """The parsed python file; raises the SyntaxError (the same one each time) the way ast.parse would."""
        if path not in self._trees:
            try: self._trees[path] = (ast.parse(self.text(path)), None)
            except SyntaxError as e: self._trees[path] = (None, e)
        t, e = self._trees[path]
        if e is not None: raise e
        return t
    def json(self, path):
        """(value, error): strict JSON, duplicate keys refused. The value is a fresh copy; the error is the finding text, None when the file parses."""
        if path not in self._jsons:
            try: self._jsons[path] = (json.loads(self.text(path), object_pairs_hook=_no_dup_keys), None)
            except ValueError as e: self._jsons[path] = (None, "%s: %s" % (self.rel(path), e))
        v, e = self._jsons[path]
        return copy.deepcopy(v), e
    def table(self):
        """(the table definition, its name, its GSI list), fresh each call; a definition that does not parse reads as {}."""
        tab = self.json(self.M + "/schemas/orders.table.json")[0] or {}
        return tab, tab.get("table_name", ""), tab.get("global_secondary_indexes", [])
    @lazy
    def _walked(self):
        hygiene, have = [], []
        for dp, dn, fn in os.walk(self.R):
            dn[:] = [d for d in dn if d != ".git"]
            for n in dn + fn:
                full = os.path.join(dp, n)
                if n == "__pycache__" or re.search(r"(\.pyc|\.bak|\.orig|\.swp|\.partial|~)$", n): hygiene.append("%s does not belong in the tree" % self.rel(full))
            for n in fn: have.append(self.rel(os.path.join(dp, n)))
        have = [h for h in have if not h.endswith((".pyc", ".bak", ".orig", ".swp", ".partial", "~")) and "__pycache__" not in h]
        if not self.manifest:   # an assembled repository holds other units and the root files: the closed world is this unit's own paths only
            have = [h for h in have if h.startswith("dynamodb/") or os.path.basename(h).startswith("dynamodb-") or h == "scripts/repo_units.py"]
        return tuple(hygiene), tuple(have)
    @lazy
    def hygiene(self): return self._walked[0]
    @lazy
    def have(self): return self._walked[1]
    @lazy
    def compose(self): return "\n".join(lines_nocomment(self.text(self.M + "/compose.yml")))
    @lazy
    def readme(self): return self.text(self.M + "/README.md")
    @lazy
    def ledger_suffix(self):
        """migrate.py's LEDGER_SUFFIX literal, None when it has none or does not parse (the IAM rule falls back to _ledger)."""
        try: mg = self.tree(self.M + "/bootstrap/migrate.py")
        except SyntaxError: return None
        return next((n_.value.value for n_ in mg.body if isinstance(n_, ast.Assign) and any(isinstance(t_, ast.Name) and t_.id == "LEDGER_SUFFIX" for t_ in n_.targets) and isinstance(n_.value, ast.Constant)), None)
    @lazy
    def metrics(self):
        """(required, contract, cloud) name -> dashboard-only, as read-only mappings, and the duplicate-name findings in file order."""
        ob = self.M + "/observability"; lists, dups = [], []
        for f in ("required-metrics.txt", "contract-metrics.txt", "cloud-metrics.txt"):
            d = {}
            for l in self.text(ob + "/" + f).splitlines():
                if l.strip() and not l.lstrip().startswith("#"):
                    w = l.split("#")[0].split()
                    if not w: continue
                    if w[0] in d: dups.append("%s lists %s twice" % (self.rel(ob + "/" + f), w[0]))
                    d[w[0]] = "dashboard-only" in l
            lists.append(MappingProxyType(d))
        return tuple(lists), tuple(dups)
    @lazy
    def runbook(self):
        rb = self.text(self.M + "/observability/RUNBOOK.md")
        return rb, tuple(re.findall(r"^##\s+(\S+)\s*$", rb, re.M))
    @lazy
    def alerts(self): return build_alerts(self)

# ---- pure helpers: they read their arguments and nothing else ------------------------------------------------------------------------------------------
EXPECTED = """module.json
scripts/dynamodb-check.sh scripts/dynamodb-live.sh scripts/repo_units.py scripts/tests/dynamodb-selftest.sh scripts/tests/dynamodb-behaviour-test.py
scripts/tests/dynamodb-live-mutants.sh scripts/tests/dynamodb-retry-test.py scripts/tests/dynamodb-migrations-test.py scripts/tests/dynamodb-probe-test.py
dynamodb/Makefile dynamodb/README.md dynamodb/.gitignore dynamodb/image.lock dynamodb/compose.yml
dynamodb/schemas/orders.table.json dynamodb/access/patterns.json
dynamodb/bootstrap/ddb.py dynamodb/bootstrap/apply_tables.py dynamodb/bootstrap/retry.py dynamodb/bootstrap/migrate.py dynamodb/bootstrap/probe.py
dynamodb/observability/RUNBOOK.md dynamodb/observability/image.lock dynamodb/observability/required-metrics.txt dynamodb/observability/contract-metrics.txt dynamodb/observability/cloud-metrics.txt
dynamodb/observability/alerts/dynamodb.rules.yml dynamodb/observability/alerts/dynamodb.rules.test.yml
dynamodb/observability/alerts/dynamodb-cloud-unverified.rules.yml dynamodb/observability/alerts/dynamodb-cloud-unverified.rules.test.yml
dynamodb/migrations/0001_baseline.json
dynamodb/iam/app.policy.json dynamodb/iam/offline-job.policy.json dynamodb/iam/migrator.policy.json""".split()
def lines_nocomment(text):
    out = []
    for l in text.splitlines():
        if l.lstrip().startswith("#"): continue
        out.append(re.sub(r"\s+#\s.*$", "", l))
    return out
def parse_lock(text):
    """image.lock lines `key=value` (comments and blanks skipped): (the entries as a read-only mapping, the keys that appear again, once per repeat)."""
    lock, repeated = {}, []
    for l in text.splitlines():
        if l.strip() and not l.lstrip().startswith("#"):
            k, _, v = l.partition("=")
            if k.strip() in lock: repeated.append(k.strip())
            lock[k.strip()] = v.strip()
    return MappingProxyType(lock), tuple(repeated)
def strict_json(ctx, fail, path):
    """The JSON file as a fresh value, or None after one finding; duplicate keys are refused."""
    v, err = ctx.json(path)
    if err: fail(err)
    return v
norm = lambda x: re.sub(r"\s+", " ", str(x)).strip()
OPS = ("GetItem", "Query", "PutItem", "UpdateItem", "TransactWriteItems")
def covers_of(f):
    out = []
    for d in f.decorator_list:
        if isinstance(d, ast.Call) and isinstance(d.func, ast.Name) and d.func.id == "covers":
            out += [a.value for a in d.args if isinstance(a, ast.Constant) and isinstance(a.value, str)]
    return out
def dict_get(dn, key):
    for k, v in zip(dn.keys, dn.values):
        if isinstance(k, ast.Constant) and k.value == key: return v
    return None
def cons(nd): return nd.value if isinstance(nd, ast.Constant) else None
def callargs(c):
    op = c.args[0] if c.args and not isinstance(c.args[0], ast.Starred) else next((k.value for k in c.keywords if k.arg == "op"), None)
    pl = c.args[1] if len(c.args) > 1 and not isinstance(c.args[1], ast.Starred) else next((k.value for k in c.keywords if k.arg == "payload"), None)
    return op, pl
SAFE_CONST = (ast.Constant, ast.Compare, ast.BoolOp, ast.UnaryOp, ast.Not, ast.And, ast.Or, ast.Eq, ast.NotEq, ast.Lt, ast.LtE, ast.Gt, ast.GtE, ast.Is, ast.IsNot, ast.In, ast.NotIn, ast.Tuple, ast.List, ast.Load)
def const_value(t):
    """(known, value): a condition built only from literals is decidable; anything else is not."""
    if t is None or not all(isinstance(x, SAFE_CONST) for x in ast.walk(t)): return (False, None)
    try: return (True, bool(eval(compile(ast.Expression(t), "<const>", "eval"), {"__builtins__": {}}, {})))
    except Exception: return (False, None)
def falsy(t): k, v = const_value(t); return k and not v
def truthy(t): k, v = const_value(t); return k and v
def has_cond(dn, expr):
    for sub in ast.walk(dn):
        if isinstance(sub, ast.Dict):
            v = dict_get(sub, "ConditionExpression")
            if v is not None and cons(v) is not None and norm(cons(v)) == norm(expr): return True
    return False
def num_consts(tree):
    out = {}
    for nd in tree.body:
        if isinstance(nd, ast.Assign) and len(nd.targets) == 1 and isinstance(nd.targets[0], ast.Name) and isinstance(nd.value, ast.Constant) \
           and isinstance(nd.value.value, (int, float)) and not isinstance(nd.value.value, bool): out[nd.targets[0].id] = nd.value.value
    return out
def str_set(tree, name):
    for nd in tree.body:
        if isinstance(nd, ast.Assign) and len(nd.targets) == 1 and isinstance(nd.targets[0], ast.Name) and nd.targets[0].id == name:
            v = nd.value
            if isinstance(v, ast.Call) and isinstance(v.func, ast.Name) and v.func.id == "frozenset" and len(v.args) == 1: v = v.args[0]
            if isinstance(v, (ast.Set, ast.Tuple, ast.List)) and all(isinstance(e, ast.Constant) and isinstance(e.value, str) for e in v.elts): return {e.value for e in v.elts}
    return None
def fn_of(tree, name): return next((n_ for n_ in ast.walk(tree) if isinstance(n_, ast.FunctionDef) and n_.name == name), None)
def names_in(node): return {x.id for x in ast.walk(node) if isinstance(x, ast.Name)}
def strs_in(node): return [x.value for x in ast.walk(node) if isinstance(x, ast.Constant) and isinstance(x.value, str)]
def raises_name(node, nm): return any(isinstance(r_, ast.Raise) and isinstance(r_.exc, ast.Call) and isinstance(r_.exc.func, ast.Name) and r_.exc.func.id == nm for r_ in ast.walk(node))
def has_while(node): return any(isinstance(x, ast.While) for x in ast.walk(node))
def cond_dict_has(node, needle):
    for d_ in ast.walk(node):
        if isinstance(d_, ast.Dict):
            for k_, v_ in zip(d_.keys, d_.values):
                if isinstance(k_, ast.Constant) and k_.value == "ConditionExpression" and needle in "".join(strs_in(v_)): return True
    return False
def comments_of(src):
    out = {}
    try:
        for t in tokenize.generate_tokens(io.StringIO(src).readline):
            if t.type == tokenize.COMMENT: out[t.start[0]] = t.string
    except (tokenize.TokenError, IndentationError): pass
    return out
RETRY_TEST = "scripts/tests/dynamodb-retry-test.py"   # scripted fake `send` only, never an endpoint: its operations are data (see RETRY below)
OFFLINE_DIR = "dynamodb/offline/"   # the only place an offline job may live; application code (bootstrap/, scripts/) never may carry the marker
def marked(cm, ln, path=""):
    if not path.startswith(OFFLINE_DIR): return False
    for k in (ln, ln - 1):
        m = re.match(r"#\s*offline-job:\s*(.{8,})$", cm.get(k, ""))
        if m: return True
    return False
def alert_cases(src):
    """(alertname, state) per alert_rule_test item, keys in any order; state is quiet (`[]`, `[ ]`, comment cut first), fire (a non-empty flow list, or a block list under the key,
    also with a comment on the key line) or undecl (omitted key, bare key, null, ~: the pinned rule tool reads all of them like `[]`, the module wants the case stated).
    Guards honest drift, not an evasive author."""
    tl = []
    for x in src.splitlines():
        if x.strip() and not x.lstrip().startswith("#"):
            t = re.sub(r"(^|\s)#.*", "", x).strip()
            if t: tl.append((len(x) - len(x.lstrip()), t))
    out, i = [], 0
    while i < len(tl):
        if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not re.match(r"-(\s|$)", tl[i + 1][1]):
            i += 1; continue
        ii, k, items = tl[i + 1][0], i + 1, []
        while k < len(tl):
            ind, tx = tl[k]
            dash = re.match(r"-(\s|$)", tx) is not None
            if ind < ii or (ind == ii and not dash): break
            if ind == ii and dash: items.append([])
            items[-1].append(k); k += 1
        for it in items:
            name, state, kc = None, "undecl", ii + 2
            for k2 in it:
                ind, tx = tl[k2]
                if k2 == it[0]:
                    m = re.match(r"-\s*", tx); kc = ii + m.end(); tx, ind = tx[m.end():], kc
                if ind != kc: continue
                m = re.fullmatch(r"alertname:\s*(\S+)", tx)
                if m: name = m.group(1).strip("\"'")
                if tx.startswith("exp_alerts:"):
                    rest = tx[len("exp_alerts:"):].strip()
                    nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                    if re.fullmatch(r"\[\s*\]", rest): state = "quiet"
                    elif rest.startswith("["): state = "fire"
                    elif rest == "" and re.match(r"-(\s|$)", nxt[1]) and nxt[0] >= kc: state = "fire"
                    else: state = "undecl"
            if name is not None: out.append((name, state))
        i = k
    return out
class Behaviour:
    """The behaviour test's syntax tree and the maps the ACCESS rule asks it about."""
    def __init__(self, tree):
        self.tree = tree
        self.parent = {ch: nd for nd in ast.walk(tree) for ch in ast.iter_child_nodes(nd)}
        self.funcs = {f.name: f for f in ast.walk(tree) if isinstance(f, ast.FunctionDef)}
        self.modfuncs = {f.name: f for f in tree.body if isinstance(f, ast.FunctionDef)}
    def reachable_calls(self, entry):
        out, seen = [], set()
        def ends(st):
            if isinstance(st, (ast.Return, ast.Raise, ast.Continue, ast.Break)): return True
            if isinstance(st, ast.Assert) and falsy(st.test): return True
            if isinstance(st, ast.If) and truthy(st.test): return any(ends(x) for x in st.body)
            if isinstance(st, ast.If) and falsy(st.test): return any(ends(x) for x in st.orelse)
            return False
        def stmts(body, local):
            for st in body:
                visit(st, local)
                if ends(st): return
        def enter(fn, local):
            inner = dict(local); stmts(fn.body, inner)
        def visit(nd, local):
            if isinstance(nd, (ast.FunctionDef, ast.Lambda)):
                if isinstance(nd, ast.FunctionDef): local[nd.name] = nd
                return
            if isinstance(nd, ast.If) and falsy(nd.test): stmts(nd.orelse, local); return
            if isinstance(nd, ast.If) and truthy(nd.test): stmts(nd.body, local); return
            if isinstance(nd, ast.While) and falsy(nd.test): return
            if isinstance(nd, ast.Assert): return
            if isinstance(nd, ast.Try):
                stmts(nd.body, local)
                for h in nd.handlers: stmts(h.body, local)
                if not any(isinstance(x, ast.Raise) for x in nd.body): stmts(nd.orelse, local)
                stmts(nd.finalbody, local)
                return
            if isinstance(nd, ast.Call):
                fname = nd.func.id if isinstance(nd.func, ast.Name) else ""
                for ch in ast.iter_child_nodes(nd):
                    if isinstance(ch, ast.Lambda) and fname in ("eventually", "expect_error"): visit(ch.body, local)
                    else: visit(ch, local)
                if fname == "call": out.append(nd)
                tgt = local.get(fname) or self.modfuncs.get(fname)
                if tgt is not None and tgt not in seen: seen.add(tgt); enter(tgt, local)
                return
            for _name, val in ast.iter_fields(nd):
                if isinstance(val, list) and val and isinstance(val[0], ast.stmt): stmts(val, local)
                elif isinstance(val, list):
                    for x in val:
                        if isinstance(x, ast.AST): visit(x, local)
                elif isinstance(val, ast.AST): visit(val, local)
        enter(entry, {})
        return out
    def calls_in(self, f, op):
        for c in self.reachable_calls(f):
            o, pl = callargs(c)
            if o is not None and cons(o) == op and isinstance(pl, ast.Dict): yield pl
    def within(self, nd, names):
        p = self.parent.get(nd)
        while p is not None:
            if isinstance(p, ast.Call) and isinstance(p.func, ast.Name) and p.func.id in names: return True
            p = self.parent.get(p)
        return False

# ---- the observability model: one pass over the two rules files feeds ALERTS, CLOUD, PARITY, TESTS and the README alert table ---------------------------------
class AlertModel:
    def __init__(self, info, names, findings): self.info = MappingProxyType(dict(info)); self.names = tuple(names); self.findings = tuple(findings)
    def of(self, label): return [m for r, m in self.findings if r == label]
def build_alerts(ctx):
    M = ctx.M; AL = M + "/observability/alerts"
    findings = []
    def fail(rule, msg): findings.append((rule, msg))
    (req, con, cld), _dups = ctx.metrics; heads = ctx.runbook[1]
    alert_info = {}   # name -> (kind, for, severity)
    all_names = []
    for fname, kind, allowed in (("dynamodb", "probe", set(req) | set(con)), ("dynamodb-cloud-unverified", "cloud", set(cld))):
        rtxt = ctx.text("%s/%s.rules.yml" % (AL, fname)); ttxt = ctx.text("%s/%s.rules.test.yml" % (AL, fname))
        if kind == "cloud":
            if "NOT RUN HERE: names from documentation knowledge" not in rtxt: fail("CLOUD", "%s.rules.yml must say `NOT RUN HERE: names from documentation knowledge` in its header" % fname)
            if "SYNTHETIC" not in rtxt: fail("CLOUD", "%s.rules.yml must say its tests run over SYNTHETIC series" % fname)
        blocks = re.split(r"^\s*-\s*alert:\s*", rtxt, flags=re.M)[1:]
        if not blocks: fail("ALERTS", "%s.rules.yml defines no alert" % fname)
        names, used = [], set()
        for b in blocks:
            name = b.split()[0]; names.append(name); all_names.append(name)
            iscloud = re.fullmatch(r"DynamoDBCloud\w+", name) is not None
            if kind == "cloud" and not iscloud: fail("CLOUD", "%s: an alert in the documentation-only file must be named DynamoDBCloud*" % name)
            if kind == "probe" and iscloud: fail("CLOUD", "%s: a DynamoDBCloud* alert belongs in dynamodb-cloud-unverified.rules.yml" % name)
            ex = re.findall(r"^\s*expr:\s*(.*)$", b, re.M)
            if len(ex) != 1 or ex[0].strip() in ("", "|", ">", "|-", ">-"): fail("ALERTS", "%s: expr must be exactly one single-line expression" % name); ex = [""]
            fo = re.findall(r"^\s*for:\s*(\S+)\s*$", b, re.M)
            if len(fo) != 1 or not re.fullmatch(r"\d+[smh]", fo[0]): fail("ALERTS", "%s: needs exactly one `for:` duration (0m, 5m, 1h ...)" % name); fo = ["?"]
            sv = re.findall(r"^\s*severity:\s*(\S+)\s*$", b, re.M)
            if len(sv) != 1 or sv[0] not in ("warning", "critical"): fail("ALERTS", "%s: severity must be exactly one of warning, critical" % name); sv = ["?"]
            alert_info[name] = (kind, fo[0], sv[0])
            for a in ("summary", "description", "runbook"):
                if len(re.findall(r"^\s*%s:\s*\S" % a, b, re.M)) != 1: fail("ALERTS", "%s lacks exactly one non-empty %s annotation" % (name, a))
            rbk = re.search(r"^\s*runbook:\s*\"?[^\"#\s]*#([A-Za-z0-9-]+)", b, re.M)
            if not rbk or rbk.group(1) != name.lower() or name not in heads: fail("ALERTS", "%s: runbook must point at #%s and RUNBOOK.md must have a `## %s` heading" % (name, name.lower(), name))
            if kind == "cloud" and "UNVERIFIED" not in b.split("annotations:")[-1]: fail("CLOUD", "%s: the annotations must say UNVERIFIED" % name)
            for mt in re.findall(r"\b(?:aws_)?dynamodb_[A-Za-z0-9_]+", ex[0]):
                used.add(mt)
                if mt not in allowed: fail("PARITY", "%s reads %s which is not in the list of its kind (%s)" % (name, mt, "required-metrics.txt / contract-metrics.txt" if kind == "probe" else "cloud-metrics.txt"))
        if len(names) != len(set(names)): fail("ALERTS", "%s.rules.yml repeats an alert name" % fname)
        for mt, dash in (req if kind == "probe" else cld).items():
            if mt not in used and not dash: fail("PARITY", "%s is read by no alert in %s.rules.yml and is not marked dashboard-only" % (mt, fname))
        if kind == "probe":
            for mt in sorted(set(con) - used): fail("PARITY", "%s (contract-metrics.txt) is read by no alert" % mt)
        rf = re.findall(r"^rule_files:\s*\n((?:\s+-\s+\S+\s*\n)+)", ttxt, re.M)
        if len(rf) != 1 or [x.strip()[1:].strip() for x in rf[0].splitlines()] != ["%s.rules.yml" % fname]: fail("TESTS", "%s.rules.test.yml rule_files must be exactly [%s.rules.yml]" % (fname, fname))
        cases = alert_cases(ttxt)
        for an_ in sorted({a for a, st in cases if st == "undecl"}): fail("TESTS", "the alert_rule_test for %s has no exp_alerts value in %s.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (quiet) or a list (firing)" % (an_, fname))
        for an_ in sorted({a for a, _st in cases} - set(names)): fail("TESTS", "%s.rules.test.yml tests %s which %s.rules.yml does not define" % (fname, an_, fname))
        for n in names:
            if not any(a == n and st == "fire" for a, st in cases): fail("TESTS", "%s has no test where it fires" % n)
            if not any(a == n and st == "quiet" for a, st in cases): fail("TESTS", "%s has no test where it stays quiet" % n)
    if len(all_names) != len(set(all_names)): fail("ALERTS", "an alert name is used in both rules files")
    return AlertModel(alert_info, all_names, findings)

# ---- the rules, one function each ----------------------------------------------------------------------------------------------------------------------

@rule("HYGIENE")
def rule_hygiene(ctx, fail):
    """no __pycache__, .pyc, scratch or editor leftover in the tree"""
    for msg in ctx.hygiene: fail(msg)

@rule("FILES")
def rule_files(ctx, fail):
    """the file set is exactly EXPECTED (closed world), and every file this check reads could be read"""
    want = [e for e in EXPECTED if ctx.manifest or e != "module.json"]
    for e in want:
        if e not in ctx.have: fail("missing %s" % e)
    for h in ctx.have:
        if h not in want: fail("unexpected file %s (the file set is closed: add it to EXPECTED with its rule)" % h)
    for p in (("module.json",) if ctx.manifest else ()) + READS:
        if ctx.unreadable(ctx.R + "/" + p): fail("unreadable or missing: " + p)

@rule("MODULE-JSON")
def rule_module_json(ctx, fail):
    """(--manifest) module.json declares unit database/database/dynamodb at path dynamodb"""
    R = ctx.R
    if ctx.manifest:
        try:
            mj = json.loads(ctx.text(R + "/module.json")); u = mj["units"][0]
            if (mj.get("unit_kind"), u.get("kind"), u.get("language"), u.get("path")) != ("database", "database", "dynamodb", "dynamodb"):
                fail("unit must be database/database/dynamodb path dynamodb")
        except Exception as e: fail("unreadable: %s" % e)

@rule("REPO-YAML")
def rule_repo_yaml(ctx, fail):
    """(assembled repo) repo.yaml registers this unit as database/dynamodb at path dynamodb"""
    R = ctx.R
    if os.path.isfile(R + "/repo.yaml"):
        sys.dont_write_bytecode = True; sys.path.insert(0, R + "/scripts")
        try: import repo_units
        except Exception as e: repo_units = None; fail("scripts/repo_units.py is missing or unreadable (%s)" % e)
        if repo_units is not None:
            try:
                if not repo_units.registered(ctx.text(R + "/repo.yaml"), {"id": "dynamodb", "kind": "database", "language": "dynamodb", "path": "dynamodb"}):
                    fail("repo.yaml has no unit dynamodb database/database/dynamodb path dynamodb")
            except repo_units.RepoYamlError as e: fail("repo.yaml refused: %s" % e)
        sys.path.remove(R + "/scripts")

@rule("IMAGE-PIN")
def rule_image_pin(ctx, fail):
    """image.lock: amazon/dynamodb-local, tag, index digest, fresh verified_utc; compose image == lock, never latest"""
    M = ctx.M
    lock, repeated = parse_lock(ctx.text(M + "/image.lock"))
    for k in repeated: fail("image.lock repeats %s" % k)
    if lock.get("dynamodb.image") != "amazon/dynamodb-local": fail("dynamodb.image must be amazon/dynamodb-local")
    if not re.fullmatch(r"\d+\.\d+\.\d+", lock.get("dynamodb.tag", "")): fail("dynamodb.tag must be a version, never latest")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", lock.get("dynamodb.digest", "")): fail("dynamodb.digest must be sha256:<64 hex> (the index digest)")
    try:
        age = (datetime.date.today() - datetime.date.fromisoformat(lock.get("verified_utc", ""))).days
        if age > 365: fail("verified_utc is %d days old (more than 365)" % age)
        if age < 0: fail("verified_utc is in the future")
    except ValueError: fail("verified_utc missing or not YYYY-MM-DD")
    compose = ctx.compose
    imgs = re.findall(r"^\s*image:\s*(\S+)\s*$", compose, re.M)
    ref = "%s:%s@%s" % (lock.get("dynamodb.image"), lock.get("dynamodb.tag"), lock.get("dynamodb.digest"))
    if not imgs: fail("compose.yml has no image")
    for i in imgs:
        if i != ref: fail("compose image %s is not the image.lock pin %s" % (i, ref))
    if re.search(r":latest\b", compose): fail("compose.yml uses :latest")

@rule("COMPOSE")
def rule_compose(ctx, fail):
    """compose.yml hardening: non-root, read_only, cap_drop ALL, limits, loopback-only ports, tmpfs flags"""
    compose = ctx.compose
    for need, why in ((r"^\s*read_only:\s*true\s*$", "read_only: true"), (r"^\s*cap_drop:\s*\[\s*ALL\s*\]\s*$", "cap_drop: [ALL]"),
                      (r"no-new-privileges:true", "security_opt no-new-privileges:true"), (r"^\s*cpus:\s*[0-9.]+\s*$", "a cpus limit"),
                      (r"^\s*mem_limit:\s*\S+\s*$", "a mem_limit"), (r"^\s*pids_limit:\s*\d+\s*$", "a pids_limit"), (r"^\s*healthcheck:\s*$", "a healthcheck"),
                      (r"\"-disableTelemetry\"", "-disableTelemetry (telemetry is on by default in the image)"), (r"\"-inMemory\"", "-inMemory (the test bed keeps no state)")):
        if not re.search(need, compose, re.M): fail("compose.yml lacks %s" % why)
    um = re.search(r"^\s*user:\s*\"?(\d+)(?::(\d+))?\"?\s*$", compose, re.M)
    if not um or int(um.group(1)) == 0 or (um.group(2) is not None and int(um.group(2)) == 0): fail("compose.yml must run as a non-root numeric user")
    for bad in (r"^\s*privileged:", r"^\s*network_mode:", r"^\s*cap_add:", r"0\.0\.0\.0", r"^\s*pid:\s*host", r"^\s*ipc:\s*host", r"/var/run/docker\.sock"):
        if re.search(bad, compose, re.M): fail("compose.yml has a forbidden setting (%s)" % bad)
    pm = re.search(r"^\s*ports:\s*$((?:\n\s+-.*)+)", compose, re.M)
    if re.search(r"^\s*ports:", compose, re.M):
        items = re.findall(r"-\s*\"?([^\"\n]+)\"?", pm.group(1)) if pm else []
        inline = re.findall(r"^\s*ports:\s*\[(.*)\]", compose, re.M)
        for it in items + [x.strip(" \"'") for s_ in inline for x in s_.split(",") if x.strip()]:
            if not it.startswith("127.0.0.1:"): fail("published port %s is not bound to 127.0.0.1" % it)
    tm = re.search(r"^\s*tmpfs:\s*\[(.*)\]\s*$", compose, re.M)
    if not tm or not all(w in tm.group(1) for w in ("nosuid", "nodev", "size=")): fail("tmpfs /tmp must carry nosuid, nodev and size=")

@rule("TABLE")
def rule_table(ctx, fail):
    """orders.table.json: keys, one GSI, TTL, PITR, deletion protection, billing, size cap; apply_tables.py sends what the definition declares"""
    M = ctx.M
    tab = strict_json(ctx, fail, M + "/schemas/orders.table.json") or {}
    TNAME = tab.get("table_name", "")
    def keys(ks): return [(k.get("AttributeName"), k.get("KeyType")) for k in ks or []]
    if keys(tab.get("key_schema")) != [("PK", "HASH"), ("SK", "RANGE")]: fail("key_schema must be PK (HASH) + SK (RANGE)")
    adefs = {a.get("AttributeName"): a.get("AttributeType") for a in tab.get("attribute_definitions", [])}
    if not tab.get("attribute_definitions") or any(t not in ("S", "N", "B") for t in adefs.values()): fail("attribute_definitions must exist with types S/N/B")
    gsis = tab.get("global_secondary_indexes", [])
    if len(gsis) != 1: fail("this template ships exactly one GSI (the service allows 20); got %d" % len(gsis))
    for g in gsis:
        ks = keys(g.get("KeySchema"))
        if len(ks) != 2 or [t for _, t in ks] != ["HASH", "RANGE"]: fail("GSI %s needs a HASH and a RANGE key" % g.get("IndexName"))
        for a, _ in ks:
            if a not in adefs: fail("GSI %s key attribute %s is not in attribute_definitions" % (g.get("IndexName"), a))
        pt = g.get("Projection", {}).get("ProjectionType")
        if pt not in ("KEYS_ONLY", "INCLUDE"): fail("GSI %s projection must be KEYS_ONLY or INCLUDE (ALL doubles every write), got %s" % (g.get("IndexName"), pt))
        if pt == "INCLUDE" and not g["Projection"].get("NonKeyAttributes"): fail("INCLUDE projection without NonKeyAttributes")
    used = {a for k in [tab.get("key_schema", [])] + [g.get("KeySchema", []) for g in gsis] for a, _ in keys(k)}
    for a in adefs:
        if a not in used: fail("attribute %s is defined but is no key (DynamoDB refuses unused attribute definitions)" % a)
    for a, _ in keys(tab.get("key_schema")):
        if re.search(r"date|time|day|status|counter|type|flag", a, re.I): fail("partition/sort key %s looks like a low-cardinality or monotonic key (hot partition)" % a)
    if not re.search(r"cardinality|customer|high", tab.get("partition_key_design", ""), re.I) or "no date" not in tab.get("partition_key_design", ""):
        fail("partition_key_design must say why the key is high cardinality (and that no date/status/counter is a partition key)")
    ttl = tab.get("ttl", {})
    if ttl.get("enabled") is not True or not re.fullmatch(r"[a-z_]+", str(ttl.get("attribute", ""))) or "epoch" not in str(ttl.get("type", "")): fail("ttl must be enabled on a named attribute, Number epoch seconds")
    if tab.get("point_in_time_recovery") is not True: fail("point_in_time_recovery must be true")
    if tab.get("deletion_protection") is not True: fail("deletion_protection must be true")
    if tab.get("item_size_max_bytes") != 409600: fail("item_size_max_bytes must be 409600 (400 KB, the service limit counted with attribute names)")
    bm = tab.get("billing_mode")
    if bm not in ("PAY_PER_REQUEST", "PROVISIONED"): fail("billing_mode must be PAY_PER_REQUEST or PROVISIONED")
    if len(tab.get("billing_decision", "")) < 120 or "PROVISIONED" not in tab.get("billing_decision", ""): fail("billing_decision must state the on-demand vs provisioned rule")
    if bm == "PROVISIONED" and not (tab.get("provisioned_throughput") and tab.get("autoscaling")): fail("PROVISIONED needs provisioned_throughput and autoscaling min/max/target")
    if not re.fullmatch(r"[A-Za-z0-9_.-]{3,255}", TNAME): fail("table_name invalid")
    try:
        at = ctx.tree(M + "/bootstrap/apply_tables.py"); sent_ops = set(); dkeys = set(); subs = set()
        for nd in ast.walk(at):
            if isinstance(nd, ast.Call) and isinstance(nd.func, ast.Name) and nd.func.id == "call" and nd.args and isinstance(nd.args[0], ast.Constant): sent_ops.add(nd.args[0].value)
            if isinstance(nd, ast.Dict): dkeys |= {k.value for k in nd.keys if isinstance(k, ast.Constant)}
            if isinstance(nd, ast.Subscript) and isinstance(nd.slice, ast.Constant): subs.add(nd.slice.value)
        for need in ("CreateTable", "UpdateTable", "DescribeTable", "UpdateTimeToLive", "DescribeTimeToLive", "UpdateContinuousBackups", "DescribeContinuousBackups"):
            if need not in sent_ops: fail("apply_tables.py never calls %s although the definition declares what it sets" % need)
        for need in ("DeletionProtectionEnabled", "BillingMode", "PointInTimeRecoveryEnabled", "TimeToLiveSpecification", "GlobalSecondaryIndexes"):
            if need not in dkeys: fail("apply_tables.py never sends %s" % need)
        for need in ("billing_mode", "deletion_protection", "point_in_time_recovery", "ttl", "global_secondary_indexes", "key_schema"):
            if need not in subs: fail("apply_tables.py never reads schema[%r]" % need)
        for nd in ast.walk(at):
            if isinstance(nd, ast.ExceptHandler) and isinstance(nd.type, ast.Name) and nd.type.id == "DdbError":
                raises = [x for x in ast.walk(nd) if isinstance(x, ast.Raise)]
                guarded = [i_ for i_ in ast.walk(nd) if isinstance(i_, ast.If) and any(isinstance(x, ast.Raise) for x in ast.walk(i_))]
                if not raises: fail("apply_tables.py line %d: an `except DdbError` that never re-raises hides real service errors (only a named code may be ignored)" % nd.lineno)
                elif not guarded and not any(isinstance(x, ast.Raise) and x.exc is None for x in raises) and len(raises) == 0: fail("unreachable")
    except SyntaxError as e: fail("apply_tables.py does not parse: %s" % e)

@rule("ACCESS")
def rule_access(ctx, fail):
    """patterns.json vs the README table vs the behaviour tests: each pattern's test makes the real call (operation, key condition, index, limit)"""
    M = ctx.M
    _, TNAME, gsis = ctx.table()
    INDEXES = {"table"} | {g.get("IndexName") for g in gsis}
    pat = (strict_json(ctx, fail, M + "/access/patterns.json") or {}).get("patterns", [])
    ids = [p.get("id") for p in pat]
    if not pat or len(set(ids)) != len(ids): fail("patterns.json: no patterns or duplicate ids")
    bt = os.path.normpath(M + "/../scripts/tests/dynamodb-behaviour-test.py")
    try: bttree = ctx.tree(bt)
    except SyntaxError as e: bttree = ast.parse(""); fail("behaviour test does not parse: %s" % e)
    bt = Behaviour(bttree)
    for p in pat:
        pid = p.get("id", "?"); op = p.get("operation"); idx = p.get("index"); kc = p.get("key_condition", "")
        if op not in OPS: fail("%s: operation %r is not allowed (Query/GetItem/PutItem/UpdateItem/TransactWriteItems; Scan is refused)" % (pid, op)); continue
        if idx not in INDEXES: fail("%s: index %r is not the table or a declared GSI" % (pid, idx))
        if idx != "table" and (op != "Query" or p.get("consistent_read") is not False): fail("%s: a GSI is read with Query and never with a consistent read" % pid)
        if op == "Query" and not re.match(r"^[A-Za-z0-9]+ = :[a-z]+\b", kc): fail("%s: a Query binds the partition key by equality first" % pid)
        if op == "Query" and not (isinstance(p.get("page_limit"), int) and 1 <= p["page_limit"] <= 100): fail("%s: a Query declares page_limit 1..100" % pid)
        for fld in ("expected_items", "cost_class", "name"):
            if not str(p.get(fld, "")).strip(): fail("%s lacks %s" % (pid, fld))
        f = bt.funcs.get(p.get("test"))
        if f is None: fail("%s: test %s does not exist in the behaviour tests" % (pid, p.get("test"))); continue
        if pid not in covers_of(f): fail("%s: %s is not tagged @covers(%r)" % (pid, p["test"], pid)); continue
        ok = False
        for dn in bt.calls_in(f, op):
            cr = dict_get(dn, "ConsistentRead"); cr_ok = (cons(cr) is True) == bool(p.get("consistent_read")) if cr is not None else not p.get("consistent_read")
            if op == "Query":
                ix = dict_get(dn, "IndexName"); kx = dict_get(dn, "KeyConditionExpression"); lim = dict_get(dn, "Limit")
                ok = ok or (kx is not None and cons(kx) is not None and norm(cons(kx)) == norm(kc) and (cons(ix) == idx if idx != "table" else ix is None)
                            and lim is not None and cons(lim) == p.get("page_limit") and cr_ok)
            elif op == "GetItem": ok = ok or (dict_get(dn, "Key") is not None and dict_get(dn, "TableName") is not None and cr_ok)
            elif op == "TransactWriteItems":
                ti = dict_get(dn, "TransactItems")
                ok = ok or (has_cond(dn, kc) and isinstance(ti, ast.List) and len(ti.elts) == p.get("page_limit"))
            else: ok = ok or has_cond(dn, kc)
        if not ok: fail("%s: %s makes no literal call(%r, {...}) with the pattern's %s%s" % (pid, p["test"], op, "key condition " + kc if op == "Query" else "condition " + kc if op != "GetItem" else "Key", " and IndexName " + idx if idx != "table" else ""))
    for f in bt.funcs.values():
        for pid in covers_of(f):
            if pid not in ids: fail("%s tags @covers(%r) which is no pattern" % (f.name, pid))
    for c in ast.walk(bt.tree):
        if isinstance(c, ast.Call) and isinstance(c.func, ast.Name) and c.func.id == "call" and callargs(c)[0] is not None and cons(callargs(c)[0]) == "Query" \
           and isinstance(callargs(c)[1], ast.Dict) and dict_get(callargs(c)[1], "IndexName") is not None and not bt.within(c, ("eventually", "expect_error")):
            fail("behaviour test line %d: an index Query outside eventually()/expect_error() asserts read-your-writes on a GSI" % c.lineno)
    for nd in ast.walk(bt.tree):
        if isinstance(nd, ast.Dict):
            tn = dict_get(nd, "TableName")
            if tn is not None and not (isinstance(tn, ast.Name) and tn.id == "TABLE"): fail("behaviour test line %d: TableName must be the pinned TABLE constant" % nd.lineno)
    for nd in bt.tree.body:
        if isinstance(nd, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "TABLE" for t in nd.targets) and cons(nd.value) != TNAME:
            fail("behaviour test TABLE is %r, the table definition says %r" % (cons(nd.value), TNAME))
    # the run-time half: the client records what it sends and the behaviour run checks it

    try:
        ddt = ctx.tree(M + "/bootstrap/ddb.py")
        rec = [c for fn_ in ast.walk(ddt) if isinstance(fn_, ast.FunctionDef) and fn_.name == "call" for c in ast.walk(fn_)
               if isinstance(c, ast.Call) and isinstance(c.func, ast.Attribute) and c.func.attr == "append" and isinstance(c.func.value, ast.Name) and c.func.value.id == "SENT"]
        if not rec: fail("ddb.call does not record the operations it sends (SENT.append): the run-time recorder is gone")
    except SyntaxError: pass
    main_fn = bt.funcs.get("main")
    if not (main_fn and any(isinstance(c, ast.Call) and isinstance(c.func, ast.Name) and c.func.id == "check_recorded_operations" for c in ast.walk(main_fn))):
        fail("main() of the behaviour test does not run check_recorded_operations()")
    for g in gsis:
        if not any(p.get("index") == g.get("IndexName") for p in pat): fail("GSI %s is referenced by no access pattern (an orphan index costs every write)" % g.get("IndexName"))
    rows = access_table_rows(ctx.readme) or {}
    for p in pat:
        r = rows.get(p.get("id"))
        if r is None: fail("%s is missing from the README access-pattern table" % p.get("id")); continue
        if (r[2], r[3], norm(r[4]), r[6]) != (p.get("operation"), p.get("index"), norm(p.get("key_condition")), p.get("test")): fail("%s: README row does not match patterns.json (operation, index, key condition, test)" % p.get("id"))
        if not r[5].strip(): fail("%s: README row has no item count / cost class" % p.get("id"))
    for pid in rows:
        if pid not in ids: fail("README lists %s which is no pattern" % pid)

@rule("NO-SCAN")
def rule_no_scan(ctx, fail):
    """no Scan in any python, shell or json file (unless marked offline-job); the request recorder is touched only where it belongs; no dynamic call round the client"""
    R = ctx.R
    for h in [x for x in ctx.have if x.endswith(".py") and x not in ("dynamodb/bootstrap/ddb.py", "scripts/repo_units.py")]:
        try: tr_ = ctx.tree(R + "/" + h)
        except SyntaxError: continue
        allowed_fn = {"SENT": "check_recorded_operations", "begin_test": "main"} if h == "scripts/tests/dynamodb-behaviour-test.py" else {}
        pm_ = {ch: pn for pn in ast.walk(tr_) for ch in ast.iter_child_nodes(pn)}
        for nd in ast.walk(tr_):
            nm = nd.id if isinstance(nd, ast.Name) else nd.attr if isinstance(nd, ast.Attribute) else ""
            if isinstance(nd, ast.ImportFrom) and any(a_.name in ("SENT", "begin_test") for a_ in nd.names) and h != "scripts/tests/dynamodb-behaviour-test.py":
                fail("%s:%d: imports the request recorder" % (h, nd.lineno))
            if nm in ("SENT", "begin_test", "_current_test"):
                fn_ = pm_.get(nd)
                while fn_ is not None and not isinstance(fn_, ast.FunctionDef): fn_ = pm_.get(fn_)
                if fn_ is None or allowed_fn.get(nm) != fn_.name:
                    fail("%s:%d: %s is the request recorder: only ddb.py writes it, only %s touches it" % (h, nd.lineno, nm, allowed_fn.get(nm, "ddb.py")))
                elif nm == "SENT":
                    par = pm_.get(nd)
                    if (isinstance(par, ast.Attribute) and par.attr not in ("__len__",)) or isinstance(nd.ctx if hasattr(nd, "ctx") else None, (ast.Store, ast.Del)):
                        fail("%s:%d: SENT is read-only outside ddb.py (no method call, no assignment)" % (h, nd.lineno))
    pyfiles = [h for h in ctx.have if h.endswith(".py")]
    for h in pyfiles:
        src = ctx.text(R + "/" + h)
        try: tree = ctx.tree(R + "/" + h)
        except SyntaxError as e: fail("%s does not parse: %s" % (h, e)); continue
        cm = comments_of(src)
        pmap = {ch: pn for pn in ast.walk(tree) for ch in ast.iter_child_nodes(pn)}
        ddb_names = set()   # the names `import ddb [as x]` / `from ... import ddb [as x]` bind in this file
        for nd in ast.walk(tree):
            if isinstance(nd, ast.Import): ddb_names |= {a_.asname or a_.name for a_ in nd.names if a_.name == "ddb"}
            if isinstance(nd, ast.ImportFrom): ddb_names |= {a_.asname or a_.name for a_ in nd.names if a_.name == "ddb"}
        for nd in ast.walk(tree):
            bad = None
            if isinstance(nd, ast.Constant) and isinstance(nd.value, str) and re.search(r"(^|[.:_ ])scan$|^scan\b", nd.value.strip(), re.I) and len(nd.value) < 40: bad = "string %r" % nd.value
            if isinstance(nd, ast.Call):
                fn = nd.func.id if isinstance(nd.func, ast.Name) else nd.func.attr if isinstance(nd.func, ast.Attribute) else ""
                if re.fullmatch(r"(scan|scan_table|paginate_scan)", fn, re.I): bad = "call %s()" % fn
            if isinstance(nd, ast.Name) and nd.id in ("call", "call_with_retry") and not (isinstance(pmap.get(nd), ast.Call) and pmap[nd].func is nd): bad = "`call` used as a value (alias): operations sent through it cannot be read"
            if isinstance(nd, ast.ImportFrom) and any(a.name in ("call", "call_with_retry") and a.asname for a in nd.names): bad = "`call` / `call_with_retry` imported under another name"
            if isinstance(nd, (ast.Import, ast.ImportFrom)) and h != "dynamodb/bootstrap/ddb.py" and h != "scripts/repo_units.py":
                mods_ = [a_.name for a_ in nd.names] if isinstance(nd, ast.Import) else [nd.module or ""]
                for m_ in mods_:
                    if m_.split(".")[0] in ("urllib", "http", "socket", "ssl", "subprocess", "requests", "importlib", "ctypes", "asyncio", "httpx", "aiohttp", "pty", "multiprocessing", "builtins"): bad = "import of %s: the only way to reach the endpoint is ddb.call" % m_
            OSBAN = r"(system|popen|exec[a-z]*|spawn[a-z]*|posix_spawn[a-z]*|fork[a-z]*|startfile)"
            if isinstance(nd, ast.Attribute) and isinstance(nd.value, ast.Name) and nd.value.id == "os" and re.fullmatch(OSBAN, nd.attr): bad = "os.%s: process spawning goes round the client" % nd.attr
            if isinstance(nd, ast.ImportFrom) and nd.module == "os" and any(re.fullmatch(OSBAN, a_.name) for a_ in nd.names): bad = "from os import a process-spawning function"
            if isinstance(nd, ast.Attribute) and nd.attr in ("__dict__", "__builtins__", "__globals__"): bad = "%s: dynamic attribute access the check cannot read" % nd.attr
            if isinstance(nd, ast.Name) and nd.id in ("__builtins__", "__dict__"): bad = "%s: dynamic access the check cannot read" % nd.id
            if isinstance(nd, ast.Attribute) and nd.attr == "modules" and isinstance(nd.value, ast.Name) and nd.value.id == "sys": bad = "sys.modules: swapping a module round the check"
            if isinstance(nd, ast.Attribute) and isinstance(nd.ctx, (ast.Store, ast.Del)) and isinstance(nd.value, ast.Name) and nd.value.id in ddb_names: bad = "store on the ddb client module (%s.%s): the client cannot be replaced from a test" % (nd.value.id, nd.attr)
            if isinstance(nd, ast.Name) and nd.id in ("eval", "exec", "getattr", "setattr", "delattr", "__import__", "globals", "locals", "vars", "compile"): bad = "dynamic name %s: operation the check cannot read" % nd.id
            if h != RETRY_TEST and isinstance(nd, ast.Call) and ((isinstance(nd.func, ast.Name) and nd.func.id in ("call", "call_with_retry")) or (isinstance(nd.func, ast.Attribute) and nd.func.attr in ("call", "call_with_retry"))):
                o_ = callargs(nd)[0]
                if not (isinstance(o_, ast.Constant) and isinstance(o_.value, str)): bad = "operation the check cannot read (not a string literal, or passed with * / **)"
            if bad and not marked(cm, nd.lineno, h): fail("%s:%d: %s; Scan is refused unless the line carries `# offline-job: <reason>` AND the file is under %s" % (h, nd.lineno, bad, OFFLINE_DIR) if not bad.startswith("store on the ddb") else "%s:%d: %s" % (h, nd.lineno, bad))
    for h in [x for x in ctx.have if x.endswith(".sh") and x not in ("scripts/dynamodb-check.sh", "scripts/tests/dynamodb-selftest.sh")]:   # these two name Scan as data
        for i, l in enumerate(ctx.text(R + "/" + h).splitlines(), 1):
            if l.lstrip().startswith("#"): continue
            if re.search(r"dynamodb\s+scan\b|DynamoDB_20120810\.Scan|\"Scan\"", l) and not (h.startswith(OFFLINE_DIR) and re.search(r"#\s*offline-job:\s*\S.{7,}", l)): fail("%s:%d: Scan in shell without `# offline-job: <reason>`" % (h, i))

@rule("README")
def rule_readme(ctx, fail):
    """required sections and tokens, the access table and the alert table held equal to patterns.json and the rules files"""
    readme = ctx.readme
    mig_sec_ = readme.split("\n## Migrations ledger\n", 1)[1].split("\n## ", 1)[0] if "\n## Migrations ledger\n" in readme else ""
    for need_ in ("Emulator-only", "fixed dummy", "request-signing client", "CONTRACT"):   # a reader deciding to use migrations must see, IN that section, that nothing here signs a request
        if need_ not in mig_sec_: fail("the Migrations ledger section must say the runner is emulator-only and that production needs a request-signing client (missing %r)" % need_)
    if access_table_rows(readme) is None: fail("README.md lacks the <!-- access-patterns:begin/end --> table")
    if "Scan" not in readme or "offline" not in readme: fail("README must state the no-Scan rule and the offline-job exception")
    for need in ("## Access patterns", "## Proven on the emulator", "## True only in the service", "## Not provable here", "## Alarms an operator must create", "## Alerts and the probe", "## Probe series", "## What the observability pass does not prove", "## Settings", "## Retry contract", "## Migrations ledger", "## What the second pass does not prove", "UnprocessedRemaining", "full jitter", "--allow-destructive", "is the caller's word",
                 "capacity is not enforced", "accepts any credentials", "400 KB", "hot partition", "eventually consistent", "PAY_PER_REQUEST", "PROVISIONED",
                 "never validated against real IAM", "NOT a sandbox", "REAL concurrency", "Caller contract for a replay", "ReturnValuesOnConditionCheckFailure: ALL_OLD", "must therefore outlast", "does NOT send the API's own `ClientRequestToken`", "100 actions", "4 MB", "before a filter expression", "few days", "Emulator choice", "AWS's own terms", "Swap point", "acceptance test", "DynamoDB Local", "not DynamoDB", "Scan", "LastEvaluatedKey"):
        if need not in readme: fail("README.md lacks `%s`" % need)
    ap = re.search(r"## Alerts and the probe\n(.*?)(?=\n## |\Z)", readme, re.S); apt = ap.group(1) if ap else ""
    for need in ("NOT RUN HERE", "names from documentation knowledge", "no live proof exists", "required-metrics.txt", "contract-metrics.txt", "cloud-metrics.txt", "dynamodb-cloud-unverified.rules.yml", "promtool on synthetic series only", "DynamoDB Local does not expose"):
        if need not in apt: fail("section 'Alerts and the probe' lacks `%s`" % need)
    pbs = re.search(r"## Probe series\n(.*?)(?=\n## |\Z)", readme, re.S); pbt = pbs.group(1) if pbs else ""
    for need in ("CREATING", "DescribeContinuousBackups", "UnknownOperationException", "ItemCount", "NOT reported", "CANNOT read the real service", "InternalFailure"):
        if need not in pbt: fail("section 'Probe series' lacks `%s`" % need)
    npv = re.search(r"## What the observability pass does not prove\n(.*?)(?=\n## |\Z)", readme, re.S); npt = npv.group(1) if npv else ""
    for need in ("SERVICE reports", "dynamodb_client_", "dynamodb-cloud-unverified.rules.yml", "No live proof exists", "TUNABLE", "a flake is a finding"):
        if need not in npt: fail("section 'What the observability pass does not prove' lacks `%s`" % need)
    rows = {}
    for l_ in apt.splitlines():
        c_ = [x.strip().strip("`") for x in l_.strip().strip("|").split("|")]
        if l_.startswith("|") and len(c_) == 5 and c_[0].startswith("DynamoDB"):
            if c_[0] in rows: fail("the alert table lists %s twice" % c_[0])
            rows[c_[0]] = c_
    for n_, (k_, fo_, sv_) in ctx.alerts.info.items():
        r_ = rows.get(n_)
        if not r_: fail("the alert table has no row for %s" % n_); continue
        okc = ("docs",) if k_ == "cloud" else ("contract",) if n_.startswith("DynamoDBClient") else ("live", "hermetic", "promtool-only")
        if r_[1] not in okc: fail("alert table: %s has class %r, expected one of %s" % (n_, r_[1], "/".join(okc)))
        if r_[3] != fo_ or r_[4] != sv_: fail("alert table: %s says for %s / %s, the rule says %s / %s" % (n_, r_[3], r_[4], fo_, sv_))
    for n_ in rows:
        if n_ not in ctx.alerts.info: fail("the alert table lists %s which no rules file defines" % n_)
    am = re.search(r"## Alarms an operator must create\n(.*?)(?=\n## |\Z)", readme, re.S)
    for need in ("ThrottledRequests", "SystemErrors", "ConsumedReadCapacityUnits", "ConsumedWriteCapacityUnits", "ReadThrottleEvents", "WriteThrottleEvents", "GlobalSecondaryIndexName", "dynamodb-pitr-enabled"):
        if not am or need not in "\n".join(l for l in am.group(1).splitlines() if l.startswith("|")): fail("the alarm TABLE (not the prose) lacks %s" % need)
    if not am or am.group(1).count("TableName AND Operation") < 2: fail("the alarm section must say SystemErrors and ThrottledRequests are per TableName AND Operation (an alarm on TableName alone never fires)")
    for sec, toks in (("Proven on the emulator", ("conditional", "transaction", "LastEvaluatedKey", "400 KB")), ("True only in the service", ("TTL", "GSI", "throttl", "PITR", "IAM")),
                      ("Not provable here", ("hot partition", "SigV4", "encryption"))):
        sm = re.search(r"## %s\n(.*?)(?=\n## |\Z)" % sec, readme, re.S)
        for t in toks:
            if not sm or t.lower() not in sm.group(1).lower(): fail("section '%s' lacks %s" % (sec, t))

@rule("EMULATOR-ONLY")
def rule_emulator_only(ctx, fail):
    """ddb.py refuses every endpoint host outside ALLOWED_HOSTS before it connects; no AWS credential or SDK"""
    M = ctx.M
    dd = ctx.text(M + "/bootstrap/ddb.py")
    try:
        dt = ctx.tree(M + "/bootstrap/ddb.py"); hosts = None; guard = False
        for nd in ast.walk(dt):
            if isinstance(nd, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "ALLOWED_HOSTS" for t in nd.targets) and isinstance(nd.value, ast.Tuple):
                hosts = tuple(e.value for e in nd.value.elts if isinstance(e, ast.Constant))
            if isinstance(nd, ast.FunctionDef) and nd.name == "call":
                for c in ast.walk(nd):
                    if isinstance(c, ast.If) and isinstance(c.test, ast.Compare) and isinstance(c.test.ops[0], ast.NotIn) and isinstance(c.test.comparators[0], ast.Name) \
                       and c.test.comparators[0].id == "ALLOWED_HOSTS" and any(isinstance(x, ast.Raise) for x in c.body):
                        first_open = min([u.lineno for u in ast.walk(nd) if isinstance(u, ast.Call) and isinstance(u.func, ast.Attribute) and u.func.attr in ("urlopen", "open")] or [10**9])
                        guard = c.lineno < first_open
        if hosts != ("dynamodb", "localhost", "127.0.0.1"): fail("ALLOWED_HOSTS must be exactly (dynamodb, localhost, 127.0.0.1), got %r" % (hosts,))
        if not guard: fail("call() must raise on a host not in ALLOWED_HOSTS BEFORE it calls urlopen")
        if re.search(r"AWS_(ACCESS|SECRET)|boto|botocore|sigv4", dd.replace("NOT SigV4", ""), re.I): fail("ddb.py must not read AWS credentials or import an AWS SDK")
    except SyntaxError as e: fail("ddb.py does not parse: %s" % e)

@rule("RETRY")
def rule_retry(ctx, fail):
    """retry.py: bounded attempts / delays / deadline, literal RETRYABLE and NEVER_RETRY sets, call_with_retry gated by is_retryable AND write_is_retry_safe, injected sleep"""
    M = ctx.M
    try: rt = ctx.tree(M + "/bootstrap/retry.py")
    except SyntaxError as e: fail("retry.py does not parse: %s" % e); rt = None
    if rt is not None:
        nc = num_consts(rt)
        for nm_, lo, hi in (("MAX_ATTEMPTS", 2, 10), ("BASE_DELAY_S", 0.001, 5), ("MAX_DELAY_S", 0.001, 30), ("TOTAL_DEADLINE_S", 0.1, 120)):
            v = nc.get(nm_)
            if v is None: fail("retry.py must define %s as a numeric literal (the retry policy is a constant with a bound, not a computed value)" % nm_)
            elif not lo <= v <= hi: fail("retry.py %s=%s is outside its bound [%s, %s]: a retry loop must be bounded in attempts, delay and total time" % (nm_, v, lo, hi))
        if nc.get("BASE_DELAY_S", 0) > nc.get("MAX_DELAY_S", 1e9): fail("BASE_DELAY_S exceeds MAX_DELAY_S")
        if nc.get("MAX_DELAY_S", 0) > nc.get("TOTAL_DEADLINE_S", 1e9): fail("MAX_DELAY_S exceeds TOTAL_DEADLINE_S")
        rset, nset, aset = str_set(rt, "RETRYABLE"), str_set(rt, "NEVER_RETRY"), str_set(rt, "NOT_APPLIED")
        if aset is None or (rset is not None and not aset <= rset) or not aset: fail("NOT_APPLIED (the errors that prove a request was rejected, so any write may retry) must be a non-empty literal set inside RETRYABLE")
        if rset is None or nset is None: fail("RETRYABLE and NEVER_RETRY must be literal sets of error-code strings")
        else:
            if rset & nset: fail("a code is both retryable and never-retried: %s" % sorted(rset & nset))
            for c in ("ThrottlingException", "ProvisionedThroughputExceededException", "InternalServerError"):
                if c not in rset: fail("RETRYABLE lacks %s" % c)
            for c in ("ValidationException", "ConditionalCheckFailedException", "IdempotentParameterMismatchException"):
                if c not in nset: fail("NEVER_RETRY lacks %s" % c)
        cw = fn_of(rt, "call_with_retry")
        if cw is None: fail("retry.py has no call_with_retry")
        else:
            for need in ("MAX_ATTEMPTS", "TOTAL_DEADLINE_S", "is_retryable", "write_is_retry_safe", "_pause"):
                if need not in names_in(cw): fail("call_with_retry does not use %s: attempts, deadline, error classification and write safety must all gate a retry" % need)
            if not has_while(cw) or not any(isinstance(r_, ast.Raise) for r_ in ast.walk(cw)): fail("call_with_retry must loop and re-raise the error when it gives up")
        pz = fn_of(rt, "_pause")
        if pz is None or not {"MAX_DELAY_S", "BASE_DELAY_S"} <= names_in(pz): fail("_pause must compute the delay from BASE_DELAY_S capped by MAX_DELAY_S (capped exponential, full jitter)")
        ws = fn_of(rt, "write_is_retry_safe")
        if ws is None or "ClientRequestToken" not in strs_in(ws) or "request_not_applied" not in names_in(ws) or "idempotent" not in names_in(ws):
            fail("write_is_retry_safe must decide on what the error proves (request_not_applied), a ClientRequestToken, or the caller's idempotent flag")
        if ws is not None and "ConditionExpression" in strs_in(ws): fail("write_is_retry_safe must not treat a ConditionExpression as proof a retry is safe (attribute_exists + ADD applies twice)")
        ic = fn_of(rt, "is_retryable")
        if ic is None or "_cancel_codes" not in names_in(ic) or not any(isinstance(x, ast.Call) and isinstance(x.func, ast.Name) and x.func.id == "bool" for x in ast.walk(ic)):
            fail("is_retryable must retry a cancelled transaction only when it names at least one reason (bool(codes) and all(...))")
        if "Budget" not in names_in(cw or rt): fail("call_with_retry must draw on a Budget: one call, one set of attempts and one deadline, shared by batch re-drive rounds")
        for c_ in ast.walk(rt):
            if isinstance(c_, ast.Call) and isinstance(c_.func, ast.Attribute) and c_.func.attr == "sleep" and isinstance(c_.func.value, ast.Name) and c_.func.value.id == "time":
                fail("retry.py:%d calls time.sleep directly: sleep is injected so a test never waits" % c_.lineno)

@rule("BATCH")
def rule_batch(ctx, fail):
    """retry.batch_write_all / batch_get_all re-drive what is left and raise; no other file sends a bare BatchWriteItem / BatchGetItem"""
    R, M = ctx.R, ctx.M
    try: rt = ctx.tree(M + "/bootstrap/retry.py")
    except SyntaxError: rt = None
    if rt is not None:
        for fname, key in (("batch_write_all", "UnprocessedItems"), ("batch_get_all", "UnprocessedKeys")):
            f_ = fn_of(rt, fname)
            if f_ is None or key not in strs_in(f_) or not has_while(f_) or not raises_name(f_, "UnprocessedRemaining"):
                fail("retry.py %s must re-drive %s in a loop and raise UnprocessedRemaining when work is left (a batch is never reported done with items dropped)" % (fname, key))
    for h in [x for x in ctx.have if x.endswith(".py") and x not in ("dynamodb/bootstrap/retry.py", "dynamodb/bootstrap/ddb.py", RETRY_TEST, "scripts/repo_units.py")]:
        try: tr_ = ctx.tree(R + "/" + h)
        except SyntaxError: continue
        for c_ in ast.walk(tr_):
            if isinstance(c_, ast.Call) and ((isinstance(c_.func, ast.Name) and c_.func.id in ("call", "call_with_retry")) or (isinstance(c_.func, ast.Attribute) and c_.func.attr in ("call", "call_with_retry"))):
                o_ = callargs(c_)[0]
                if isinstance(o_, ast.Constant) and o_.value in ("BatchWriteItem", "BatchGetItem"):
                    fail("%s:%d: %s sent bare: batch calls go through retry.batch_write_all / batch_get_all, which re-drive UnprocessedItems / UnprocessedKeys" % (h, c_.lineno, o_.value))

@rule("MIGRATIONS")
def rule_migrations(ctx, fail):
    """numbered step files read by the runner's own loader; migrate.py: bounded wait, claim / finish conditions, release on failure, fingerprint, destructive refusal, conditional ledger writes"""
    M = ctx.M
    try: mg = ctx.tree(M + "/bootstrap/migrate.py")
    except SyntaxError as e: fail("migrate.py does not parse: %s" % e); mg = None
    mig_files = sorted(h for h in ctx.have if h.startswith("dynamodb/migrations/"))
    if not mig_files: fail("dynamodb/migrations/ holds no step file")
    mig_actions = str_set(mg, "ACTIONS") if mg is not None else None
    mig_destr = str_set(mg, "DESTRUCTIVE_ACTIONS") if mg is not None else None
    if mg is not None and (mig_actions is None or mig_destr is None or not mig_destr <= mig_actions): fail("migrate.py must define ACTIONS and DESTRUCTIVE_ACTIONS as literal tuples of names, the second inside the first")
    # ONE PATH: the step files are validated by the runner's OWN loader (migrate.load_steps: closed set of actions, exact keys per action's params, name grammar, strict JSON,
    # no stray entry, numbering), imported from the unit being checked, so the check and the apply-time code cannot disagree. A runner that does not import is a finding.
    sys.dont_write_bytecode = True
    MIGMOD = None
    if mg is not None:
        sys.path.insert(0, M + "/bootstrap")
        try:
            import migrate as MIGMOD
        except BaseException as e_: fail("migrate.py cannot be imported to validate the steps: %s: %s" % (type(e_).__name__, e_))
        finally: sys.path.pop(0)
    if MIGMOD is not None:
        try: MIGMOD.load_steps(M + "/migrations")
        except BaseException as e_: fail("the step files are refused by migrate.load_steps: %s: %s" % (type(e_).__name__, e_))
    if mg is not None:
        mc = num_consts(mg)
        for nm_, lo, hi in (("GSI_WAIT_ATTEMPTS", 1, 600), ("GSI_WAIT_DELAY_S", 0.001, 60), ("LEASE_S", 1, 3600)):
            v = mc.get(nm_)
            if v is None: fail("migrate.py must define %s as a numeric literal" % nm_)
            elif not lo <= v <= hi: fail("migrate.py %s=%s is outside its bound [%s, %s]: the index wait and the lease are bounded" % (nm_, v, lo, hi))
        wf = fn_of(mg, "_wait")
        if wf is None or not any(isinstance(f_, ast.For) and isinstance(f_.iter, ast.Call) and isinstance(f_.iter.func, ast.Name) and f_.iter.func.id == "range"
                                 and any(isinstance(a_, ast.Name) and a_.id == "GSI_WAIT_ATTEMPTS" for a_ in f_.iter.args) for f_ in ast.walk(wf)) or not raises_name(wf, "MigrationError"):
            fail("migrate.py _wait must poll `for _ in range(GSI_WAIT_ATTEMPTS)` and raise MigrationError when the state is not reached (no unbounded wait)")
        cf, ff = fn_of(mg, "_claim"), fn_of(mg, "_finish")
        if cf is None or not cond_dict_has(cf, "attribute_not_exists(step_id)"): fail("migrate.py _claim must PutItem with a ConditionExpression of attribute_not_exists(step_id) (two runners must not both claim one step)")
        if ff is None or not cond_dict_has(ff, "claim_token = :tok"): fail("migrate.py _finish must record with a ConditionExpression on the claim token (a runner NAME is not an identity: containers share one)")
        if cf is None or "_record" not in names_in(cf) or ff is None or "_record" not in names_in(ff): fail("migrate.py _claim and _finish must resolve a conditional-check failure with a consistent read of the ledger (the first attempt may have landed)")
        ap = fn_of(mg, "act_apply_schema")
        if ap is None or "SystemExit" not in names_in(ap) or not raises_name(ap, "MigrationError"): fail("migrate.py act_apply_schema must turn apply_tables' SystemExit into MigrationError")
        if fn_of(mg, "run") is not None and not {"_still_mine", "_release", "_changed"} <= names_in(fn_of(mg, "run")): fail("migrate.py run() must recheck the claim before the action, release it when the action fails, and compare each applied step's fingerprint")
        rn_ = fn_of(mg, "run")
        if rn_ is not None:
            # STRUCTURE, not a count: every call to an action (actions[...](...)) and to _finish sits in the body of a `try` whose handler or `finally` calls _release, so a failed
            # action and a failed record each release the claim (an applied but unrecorded step must not stay blocked for the lease); one `finally:` for both is as good as two `except`s.
            par_ = {c_: p_ for p_ in ast.walk(rn_) for c_ in ast.iter_child_nodes(p_)}
            def rel_(x_): return isinstance(x_, ast.Call) and isinstance(x_.func, ast.Name) and x_.func.id == "_release"
            def broad_(h_): return h_.type is None or any(isinstance(x_, ast.Name) and x_.id in ("Exception", "BaseException") for x_ in ast.walk(h_.type))   # a narrow handler (except KeyError) is not reached on every failure
            def guarded_(c_):
                while c_ in par_:
                    ch_, c_ = c_, par_[c_]
                    if isinstance(c_, ast.Try) and ch_ in c_.body and (any(rel_(x_) for f_ in c_.finalbody for x_ in ast.walk(f_)) or any(broad_(h_) and any(rel_(x_) for x_ in ast.walk(h_)) for h_ in c_.handlers)): return True
                return False
            acts_ = [c_ for c_ in ast.walk(rn_) if isinstance(c_, ast.Call) and isinstance(c_.func, ast.Subscript) and isinstance(c_.func.value, ast.Name) and c_.func.value.id == "actions"]
            fins_ = [c_ for c_ in ast.walk(rn_) if isinstance(c_, ast.Call) and isinstance(c_.func, ast.Name) and c_.func.id == "_finish"]
            if not acts_ or not fins_ or not all(guarded_(c_) for c_ in acts_ + fins_): fail("migrate.py run() must call the action (actions[...]) and _finish each inside a `try` whose `finally`, or whose bare / `except Exception` handler, calls _release (a failed action and a failed record must both release the claim; an applied but unrecorded step must not stay blocked for the lease)")
        fp_ = fn_of(mg, "fingerprint")
        if fp_ is None or "step_files" not in names_in(fp_): fail("migrate.py fingerprint must hash the files a step references (step_files), not only the step JSON")
        rf = fn_of(mg, "run")
        if rf is None or not any(isinstance(i_, ast.If) and "allow_destructive" in names_in(i_.test) and raises_name(i_, "MigrationRefused") for i_ in ast.walk(rf)):
            fail("migrate.py run() must raise MigrationRefused under an `allow_destructive` test (a destructive step needs the explicit flag)")
        for c_ in ast.walk(mg):
            if isinstance(c_, ast.Call) and isinstance(c_.func, ast.Name) and c_.func.id == "call_with_retry":
                o_, p_ = callargs(c_)
                if isinstance(o_, ast.Constant) and o_.value in ("PutItem", "UpdateItem", "DeleteItem", "TransactWriteItems", "BatchWriteItem") and not (isinstance(p_, ast.Dict) and cond_dict_has(p_, "")):
                    fail("migrate.py:%d: a %s without a ConditionExpression: every ledger write is conditional" % (c_.lineno, o_.value))

@rule("IAM")
def rule_iam(ctx, fail):
    """policy JSON: Allow only, no wildcard, role allowlists, exact table / index ARNs; the migrator's grants equal the operations its code sends; ddb.OPERATIONS is a reviewed closed set"""
    M = ctx.M
    _, TNAME, gsis = ctx.table(); LSUF = ctx.ledger_suffix
    LARN = "arn:aws:dynamodb:REGION:ACCOUNT_ID:table/" + TNAME + (LSUF or "_ledger")   # the migration ledger table: only the migrator role reaches it
    LEDGER_ONLY = {"GetItem", "PutItem", "UpdateItem"}
    LEDGER_ACTIONS = {"CreateTable", "DescribeTable"} | LEDGER_ONLY
    ROLES = {"app": {"GetItem", "PutItem", "UpdateItem", "Query", "ConditionCheckItem"},
             "offline-job": {"Scan", "Query", "DescribeTable"},
             "migrator": {"CreateTable", "UpdateTable", "DescribeTable", "UpdateTimeToLive", "DescribeTimeToLive", "UpdateContinuousBackups", "DescribeContinuousBackups"} | LEDGER_ONLY}
    TARN = "arn:aws:dynamodb:REGION:ACCOUNT_ID:table/" + TNAME
    IARNS = {TARN + "/index/" + g.get("IndexName", "") for g in gsis}
    for role, allowed in ROLES.items():
        pol = strict_json(ctx, fail, "%s/iam/%s.policy.json" % (M, role))
        if not isinstance(pol, dict): continue
        if pol.get("Version") != "2012-10-17": fail("%s: Version must be 2012-10-17" % role)
        sts = pol.get("Statement", [])
        if not sts or not isinstance(sts, list): fail("%s: no statements" % role); continue
        sids = [x.get("Sid") for x in sts]
        if len(set(sids)) != len(sids) or not all(sids): fail("%s: statements need unique Sids" % role)
        for x in sts:
            sid = x.get("Sid")
            if x.get("Effect") != "Allow": fail("%s/%s: Effect must be Allow" % (role, sid))
            for forbidden in ("NotAction", "NotResource", "Principal", "NotPrincipal", "Condition"):
                if forbidden in x: fail("%s/%s: %s is not allowed (Condition keys such as dynamodb:LeadingKeys are a second-pass decision)" % (role, sid, forbidden))
            acts = x.get("Action"); acts = [acts] if isinstance(acts, str) else acts
            ress = x.get("Resource"); ress = [ress] if isinstance(ress, str) else ress
            if not acts or not ress: fail("%s/%s: Action and Resource are required" % (role, sid)); continue
            for a in acts:
                if "*" in a or "?" in a: fail("%s/%s: wildcard action %s" % (role, sid, a))
                elif not a.startswith("dynamodb:"): fail("%s/%s: action %s is not a dynamodb action" % (role, sid, a))
                elif a[len("dynamodb:"):] not in allowed: fail("%s/%s: action %s is outside the %s role allowlist %s" % (role, sid, a, role, sorted(allowed)))
            for r_ in ress:
                if role == "migrator" and r_ == LARN and any(a not in ["dynamodb:" + x for x in LEDGER_ACTIONS] for a in acts): fail("%s/%s: on the ledger table only %s" % (role, sid, sorted(LEDGER_ACTIONS)))
                if role == "migrator" and r_ != LARN and any(a[len("dynamodb:"):] in LEDGER_ONLY for a in acts): fail("%s/%s: item writes (GetItem/PutItem/UpdateItem) are for the ledger table only, never the data table" % (role, sid))
                if "*" in r_ or r_ not in ({TARN} | IARNS | ({LARN} if role == "migrator" else set())): fail("%s/%s: resource %s must be exactly the table or an index ARN pattern (%s)" % (role, sid, r_, TARN))
                if r_ in IARNS and any(a not in ("dynamodb:Query", "dynamodb:Scan") for a in acts): fail("%s/%s: the index ARN is only for Query/Scan" % (role, sid))
    # DRIFT: the operations the migrator's code sends (every literal operation of a call / call_with_retry in migrate.py and apply_tables.py) are EXACTLY the actions its policy
    # grants: a grant nobody uses is excess privilege, a call nobody granted fails in the service. A non-literal operation cannot be read and is refused. The client's own closed
    # set (ddb.OPERATIONS) may not carry an operation outside the reviewed list.
    REVIEWED_OPS = {"DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem", "Query", "BatchGetItem", "BatchWriteItem", "PutItem", "UpdateItem", "TransactWriteItems",
                    "CreateTable", "UpdateTable", "UpdateTimeToLive", "UpdateContinuousBackups"}
    runner_ops = set()
    for fn_, rel_ in (("migrate.py", "bootstrap/migrate.py"), ("apply_tables.py", "bootstrap/apply_tables.py")):
        try: tr_ = ctx.tree(M + "/" + rel_)
        except SyntaxError: continue
        for nd in ast.walk(tr_):
            callee_ = nd.func.id if isinstance(nd, ast.Call) and isinstance(nd.func, ast.Name) else nd.func.attr if isinstance(nd, ast.Call) and isinstance(nd.func, ast.Attribute) else ""
            if callee_ in ("call", "call_with_retry"):   # a bare call(...) AND an attribute call (retry.call_with_retry(...), ddb.call(...)): the final name decides
                if nd.args and isinstance(nd.args[0], ast.Constant) and isinstance(nd.args[0].value, str): runner_ops.add(nd.args[0].value)
                else: fail("%s:%d: the operation of a %s call is not a string literal, so the policy cannot be compared with it" % (fn_, nd.lineno, callee_))
    mig_pol = strict_json(ctx, fail, M + "/iam/migrator.policy.json") or {}
    granted = {a_[len("dynamodb:"):] for x_ in (mig_pol.get("Statement") or []) if isinstance(x_, dict) for a_ in ([x_.get("Action")] if isinstance(x_.get("Action"), str) else (x_.get("Action") or [])) if isinstance(a_, str)}
    if not runner_ops: fail("no operation was extracted from the calls of migrate.py and apply_tables.py: the policy-versus-runner comparison would pass on nothing (an extraction that finds nothing is a finding)")
    if runner_ops != granted:
        fail("migrator policy and the runner's calls differ: granted but never sent %s; sent but not granted %s" % (sorted(granted - runner_ops), sorted(runner_ops - granted)))
    try: dtree_ = ctx.tree(M + "/bootstrap/ddb.py")
    except SyntaxError: dtree_ = None
    cl_ops = str_set(dtree_, "OPERATIONS") if dtree_ is not None else None
    if cl_ops is None: fail("ddb.py must define OPERATIONS as a literal frozenset of operation names (the client's closed world)")
    elif not cl_ops <= REVIEWED_OPS: fail("ddb.py OPERATIONS carries operations outside the reviewed list: %s" % sorted(cl_ops - REVIEWED_OPS))
    if os.path.isfile(M + "/iam/app.policy.json"):
        app_acts = {a for x in (strict_json(ctx, fail, M + "/iam/app.policy.json") or {}).get("Statement", []) for a in ([x.get("Action")] if isinstance(x.get("Action"), str) else x.get("Action", []))}
        if "dynamodb:Query" not in app_acts: fail("app role lacks dynamodb:Query")
        if not (IARNS and any(r_ in IARNS for x in (strict_json(ctx, fail, M + "/iam/app.policy.json") or {}).get("Statement", []) for r_ in ([x["Resource"]] if isinstance(x.get("Resource"), str) else x.get("Resource", [])))): fail("app role reaches no index ARN although a GSI exists")

@rule("CLOUD")
def rule_cloud(ctx, fail):
    """the documentation-only alert file and the metric lists say what they are not (NOT RUN HERE, synthetic series only, UNVERIFIED)"""
    M = ctx.M
    OB = M + "/observability"
    if "promtool on synthetic series only" not in ctx.text(OB + "/contract-metrics.txt"): fail("contract-metrics.txt must say its alerts are proven by `promtool on synthetic series only`")
    if "NOT RUN HERE: names from documentation knowledge" not in ctx.text(OB + "/cloud-metrics.txt"): fail("cloud-metrics.txt must say `NOT RUN HERE: names from documentation knowledge`")
    for msg in ctx.alerts.of("CLOUD"): fail(msg)

@rule("PARITY")
def rule_parity(ctx, fail):
    """the series the alerts read, the metric lists and probe.py FAMILIES agree; no orphan name"""
    M = ctx.M
    OB = M + "/observability"
    (req, con, cld), dups = ctx.metrics
    for msg in dups: fail(msg)
    for nm, dct in (("contract-metrics.txt", con), ("cloud-metrics.txt", cld)):
        if any(dct.values()): fail("%s: dashboard-only is allowed in required-metrics.txt only (a contract or documentation name no alert reads is an orphan)" % nm)
    try:
        ptree = ctx.tree(M + "/bootstrap/probe.py")
        fam = None
        for nd in ptree.body:
            if isinstance(nd, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "FAMILIES" for t in nd.targets):
                fam = [e.elts[0].value for e in nd.value.elts if isinstance(e, ast.Tuple) and e.elts and isinstance(e.elts[0], ast.Constant)]
        if not fam: fail("probe.py defines no FAMILIES table of literal tuples")
        else:
            for nm in sorted(set(fam) - set(req)): fail("probe.py exports %s which required-metrics.txt does not list" % nm)
            for nm in sorted(set(req) - set(fam)): fail("required-metrics.txt lists %s which probe.py does not export" % nm)
            for nd in ast.walk(ptree):
                if isinstance(nd, ast.Constant) and isinstance(nd.value, str) and re.fullmatch(r"dynamodb_[a-z_]+", nd.value) and nd.value not in fam:
                    fail("probe.py names the series %s which is not in FAMILIES" % nd.value)
    except SyntaxError as e: fail("probe.py does not parse: %s" % e)
    for msg in ctx.alerts.of("PARITY"): fail(msg)

@rule("RUNBOOK")
def rule_runbook(ctx, fail):
    """one `## <AlertName>` section per alert and nothing else, each with Symptom / First look / Likely causes / Fix / Do not once"""
    rb, heads = ctx.runbook
    all_names = ctx.alerts.names
    if len(heads) != len(set(heads)): fail("RUNBOOK.md repeats a section heading")
    secs = dict((m.group(1), m.group(2)) for m in re.finditer(r"^##\s+(\S+)\s*\n(.*?)(?=^##\s|\Z)", rb, re.M | re.S))
    for h in heads:
        if h not in all_names: fail("RUNBOOK.md has a section `%s` that no alert uses" % h)
    for n in all_names:
        body = secs.get(n)
        if body is None: fail("RUNBOOK.md has no `## %s` section" % n); continue
        for lab in ("**Symptom.**", "**First look.**", "**Likely causes.**", "**Fix.**", "**Do not.**"):
            if body.count(lab) != 1: fail("section %s must have %s exactly once" % (n, lab))
        if n.startswith("DynamoDBCloud") and "UNVERIFIED" not in body: fail("section %s documents a documentation-only alert and must say UNVERIFIED" % n)
    for n in ("DynamoDBMigrationStuck", "DynamoDBMigrationFailed", "DynamoDBClientRetryBudgetExhausted"):
        if n in secs and not re.search(r"\*\*Do not\.\*\*[^\n]*(destructive|uncertain)", secs[n]): fail("section %s must say what never to re-run (a destructive or uncertain step)" % n)
    pre = rb.split("\n## ")[0]
    for need in ("probe.py", "apply_tables.py", "migrate.py", "EMULATOR", "never re-run a migration step whose outcome is uncertain"):
        if need not in pre: fail("the RUNBOOK preamble lacks `%s`" % need)

@rule("ALERTS")
def rule_alerts(ctx, fail):
    """each rules file: one-line expr, a for: duration, severity, annotations, a runbook anchor that is a heading of RUNBOOK.md, unique names"""
    for msg in ctx.alerts.of("ALERTS"): fail(msg)

@rule("TESTS")
def rule_tests(ctx, fail):
    """each rules file has a promtool test file with a firing and a quiet case per alert"""
    for msg in ctx.alerts.of("TESTS"): fail(msg)

@rule("PROM-PIN")
def rule_prom_pin(ctx, fail):
    """observability/image.lock pins one prometheus image by digest; the Makefile runs promtool check and test on both rules files"""
    M = ctx.M
    OB = M + "/observability"
    plock, repeated = parse_lock(ctx.text(OB + "/image.lock"))
    for k in repeated: fail("observability/image.lock repeats %s" % k)
    if plock.get("prometheus.image") != "quay.io/prometheus/prometheus": fail("prometheus.image must be quay.io/prometheus/prometheus")
    if not re.fullmatch(r"v\d+\.\d+\.\d+", plock.get("prometheus.tag", "")): fail("prometheus.tag must be a version, never latest")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", plock.get("prometheus.digest", "")): fail("prometheus.digest must be sha256:<64 hex> (the index digest)")
    if [k for k in plock if k.startswith("exporter.")]: fail("this module ships no exporter image: the probe is stdlib python (an exporter.* key would be an unpinned claim)")
    try:
        age = (datetime.date.today() - datetime.date.fromisoformat(plock.get("verified_utc", ""))).days
        if age > 365: fail("verified_utc is %d days old (more than 365)" % age)
        if age < 0: fail("verified_utc is in the future")
    except ValueError: fail("verified_utc missing or not YYYY-MM-DD")
    mkl = "\n".join(lines_nocomment(ctx.text(M + "/Makefile")))
    for fn_ in ("dynamodb", "dynamodb-cloud-unverified"):
        for sub in ("check", "test"):
            if not re.search(r"promtool\b[^\n]*\b%s\s+rules\s+/a/%s\.rules%s\.yml" % (sub, re.escape(fn_), "" if sub == "check" else r"\.test"), mkl): fail("the Makefile does not run `promtool %s rules` on %s" % (sub, fn_))
    if not re.search(r"observability/image\.lock", mkl): fail("the Makefile must take the prometheus image from observability/image.lock")

@rule("LIVE")
def rule_live(ctx, fail):
    """dynamodb-live.sh applies the tables, runs every test at column 0, hardens its client container; the Makefile drives the gates"""
    R, M = ctx.R, ctx.M
    live = re.sub(r"\\\n\s*", " ", "\n".join(lines_nocomment(ctx.text(R + "/scripts/dynamodb-live.sh"))))
    if re.search(r"^\s*(if|while|until)\s+(false|:|true\s*&&\s*false|\[+\s*[\"0-9a-z]+\s*(=|==|!=|-eq|-ne)\s*[\"0-9a-z]+\s*\]+)\s*;|^\s*:\s*<<|^\s*\w[^\n]*<<\s*['\"]?(\w+)['\"]?\s*$", live, re.M):
        fail("dynamodb-live.sh wraps commands in a constant condition, a `: <<` or a heredoc: the required commands could be dead code")
    for rx, why in ((r"^run_client\s+dynamodb/bootstrap/apply_tables\.py\b", "a run_client call of apply_tables.py at column 0 (not inside a function or branch)"),
                    (r"^run_client\s+scripts/tests/dynamodb-behaviour-test\.py\s*$", "a run_client call of the behaviour tests at column 0 (not inside a function or branch)"),
                    (r"^run_client\s+scripts/tests/dynamodb-migrations-test\.py\s*\|\|\s*rc=1\s*$", "a run_client call of the migration-ledger tests at column 0 that fails the run"),
                    (r"^run_client\s+scripts/tests/dynamodb-retry-test\.py\s*\|\|\s*rc=1\s*$", "a run_client call of the retry-contract tests at column 0 that fails the run"),
                    (r"^run_client\s+scripts/tests/dynamodb-probe-test\.py\s*\|\|\s*rc=1\s*$", "a run_client call of the state-probe tests at column 0 that fails the run"),
                    (r"^\s*timeout 110 docker run\b[^\n]*--cap-drop ALL[^\n]*--pids-limit[^\n]*--cpus|^\s*timeout 110 docker run\b[^\n]*--cpus[^\n]*--pids-limit[^\n]*--cap-drop ALL", "the hardened client `timeout 110 docker run` line"),
                    (r"^\s*timeout 110 docker run\b[^\n]*--read-only", "--read-only on the client docker run"),
                    (r"^\s*cleanup\(\)\s*\{[^\n}]*\bdc down -v\b", "cleanup() running dc down -v"),
                    (r"^\s*trap cleanup EXIT\s*$", "trap cleanup EXIT")):
        if not re.search(rx, live, re.M): fail("dynamodb-live.sh lacks %s" % why)
    mk = ctx.text(M + "/Makefile")
    for need in ("dynamodb-check.sh", "dynamodb-selftest.sh", "dynamodb-live.sh"):
        if need not in mk: fail("Makefile does not drive %s" % need)

# The paths the check reads, in the order it reads them; one that is read twice is listed twice. A path that cannot be read is named once per entry (FILES) and reads as empty.
READS = (
    "dynamodb/image.lock", "dynamodb/compose.yml", "dynamodb/schemas/orders.table.json", "dynamodb/bootstrap/apply_tables.py",
    "dynamodb/access/patterns.json", "scripts/tests/dynamodb-behaviour-test.py", "dynamodb/bootstrap/ddb.py", "dynamodb/README.md",
    "dynamodb/bootstrap/ddb.py", "dynamodb/bootstrap/retry.py", "dynamodb/bootstrap/migrate.py", "dynamodb/iam/app.policy.json",
    "dynamodb/iam/offline-job.policy.json", "dynamodb/iam/migrator.policy.json", "dynamodb/bootstrap/migrate.py", "dynamodb/bootstrap/apply_tables.py",
    "dynamodb/iam/migrator.policy.json", "dynamodb/bootstrap/ddb.py", "dynamodb/observability/required-metrics.txt",
    "dynamodb/observability/contract-metrics.txt", "dynamodb/observability/cloud-metrics.txt", "dynamodb/observability/contract-metrics.txt",
    "dynamodb/observability/cloud-metrics.txt", "dynamodb/bootstrap/probe.py", "dynamodb/observability/RUNBOOK.md",
    "dynamodb/observability/alerts/dynamodb.rules.yml", "dynamodb/observability/alerts/dynamodb.rules.test.yml",
    "dynamodb/observability/alerts/dynamodb-cloud-unverified.rules.yml", "dynamodb/observability/alerts/dynamodb-cloud-unverified.rules.test.yml",
    "dynamodb/observability/image.lock", "dynamodb/Makefile", "scripts/dynamodb-live.sh", "dynamodb/Makefile",
)

# ---- the table of README access rows (ACCESS holds it equal to patterns.json, README says when it is missing) -------------------------------------------------
def access_table_rows(readme):
    """{pattern id: cells} from the README's access-patterns table, None when the README has no such table."""
    tm_ = re.search(r"<!-- access-patterns:begin -->(.*?)<!-- access-patterns:end -->", readme, re.S)
    if not tm_: return None
    rows = {}
    for l in tm_.group(1).splitlines():
        cells = [c.strip().strip("`") for c in l.strip().strip("|").split("|")]
        if l.strip().startswith("|") and len(cells) == 7 and re.fullmatch(r"A\d+", cells[0]): rows[cells[0]] = cells
    return rows

def purity_check(ctx):
    """Every rule, three times over ONE context: forward, backward and in a fixed shuffle. A rule that edits what it was handed, or leaves something the next rule
    reads, answers differently in a different place of the order: the three runs must be identical. Prints a one-line verdict; 0 when pure."""
    labels = list(RULES)
    orders = (labels, labels[::-1], random.Random(20240601).sample(labels, len(labels)))
    runs = [{lb: RULES[lb](ctx) for lb in order} for order in orders]
    bad = [lb for lb in labels if any(r[lb] != runs[0][lb] for r in runs[1:])]
    n = sum(len(v) for v in runs[0].values())
    if bad: print("IMPURE %s: the findings of a rule changed with the order the rules ran in" % ", ".join(bad)); return 1
    print("PURE %d rules, %d findings, %d runs" % (len(labels), n, len(orders))); return 0

def main():
    sys.dont_write_bytecode = True
    ctx = Ctx(sys.argv[1], os.environ.get("DYNAMODB_CHECK_MANIFEST"))
    only = os.environ.get("DYNAMODB_CHECK_ONLY", "")
    if os.environ.get("DYNAMODB_CHECK_PURITY"): sys.exit(purity_check(ctx))
    fails = [f for label in ([only] if only in RULES else [] if only else RULES) for f in RULES[label](ctx)]
    if fails:
        print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1)
    print("FAIL 0")
main()
PY
exec python3 -I -B -c "$SRC" "$R"
