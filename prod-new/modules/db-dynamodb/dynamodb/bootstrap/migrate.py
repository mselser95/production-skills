#!/usr/bin/env python3
"""migrate.py [--endpoint URL] [--dir DIR] [--table NAME] [--runner ID] [--allow-destructive] - ordered, recorded table/index migrations. EMULATOR ONLY.

Steps live in dynamodb/migrations/NNNN_name.json (NNNN starts at 0001 and has no gap). A LEDGER TABLE (<table>_ledger, key step_id) holds one item
per step. Per step, in order:
  1. CLAIM    PutItem {state: STARTED, claim_token (a fresh uuid per claim), runner (a name, information only), lease_until} with a condition: no item
              yet, OR a STARTED item whose lease has expired. The loser's put is rejected and it re-reads the item.
  2. CHECK    immediately before the action: a consistent read must still show OUR claim_token, STARTED, lease not expired (a stalled runner stops here).
  3. APPLY    the action, written to be IDEMPOTENT (it looks at the real table first). If it fails, the claim is RELEASED (lease set to 0, conditional on
              the token) so the next run does not wait out the lease.
  4. RECORD   UpdateItem {state: APPLIED} conditional on claim_token = ours AND state STARTED.
Identity is the CLAIM TOKEN, never the runner name: every containerised runner can be pid 1 and share a name.
A conditional-check failure after a retried write is AMBIGUOUS (our first attempt may have landed): both CLAIM and RECORD resolve it with a strongly
consistent read and compare the token before deciding busy / lost.
A recorded step whose fingerprint differs is REFUSED: the fingerprint is the step JSON plus the sha256 of every file the step applies (apply_schema: the
schema file), and the refusal names the step and the file. A ledger row for a step number beyond the last step file (a deleted file) is refused too.
A DESTRUCTIVE step (delete_gsi) refuses unless allow_destructive is set, and the refusal comes BEFORE any step of the run is claimed.
A step another runner holds ends this run as `busy` (the order is kept: step N+1 never runs while N is unfinished).
GSI creation and deletion WAIT for the index state with a bounded number of polls (GSI_WAIT_ATTEMPTS x GSI_WAIT_DELAY_S), then fail loudly.
Writes go through retry.call_with_retry; every ledger write carries a condition and declares idempotent=True because its ambiguity is resolved by the token read.
That read-back also answers a write that ran out of retry budget on an AMBIGUOUS error (a 500, a connection reset, a socket timeout: BudgetExhausted.ambiguous).
"""
import hashlib
import json
import os
import random
import re
import sys
import time
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ddb  # noqa: E402
from ddb import DdbError  # noqa: E402
import retry  # noqa: E402
from retry import BudgetExhausted  # noqa: E402
from retry import call_with_retry  # noqa: E402

LEDGER_SUFFIX = "_ledger"
GSI_WAIT_ATTEMPTS = 60
GSI_WAIT_DELAY_S = 1.0
POLL_CALL_BOUND_S = retry.TOTAL_DEADLINE_S + retry.DEADLINE_OVERSHOOT_S   # the longest ONE DescribeTable of a poll can take: its own retry budget (one Budget per call) plus the overshoot
# The longest an action may run on its bounded waits: every poll is one call (at most POLL_CALL_BOUND_S) plus the sleep before the next. The lease left at
# the start of the action must exceed it, so LEASE_S (a full term, the renewed lease) must too: the README says what a longer lease costs.
ACTION_BOUND_S = GSI_WAIT_ATTEMPTS * (GSI_WAIT_DELAY_S + POLL_CALL_BOUND_S)
LEASE_S = 900
ACTIONS = ("apply_schema", "create_table", "create_gsi", "delete_gsi")
DESTRUCTIVE_ACTIONS = ("delete_gsi",)
STEP_KEYS = {"step", "name", "action", "destructive", "params"}
SCHEMA_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "schemas", "orders.table.json")
EXIT_REFUSED, EXIT_FAILED, EXIT_USAGE = 1, 3, 2   # a refused migration / a self-error (unreadable, malformed, service or transport failure) / a usage error: three different codes
MAX_STEP_BYTES = 64 * 1024
TABLE_NAME = re.compile(r"[A-Za-z0-9_.-]{1,255}")   # the service's grammar (it also refuses a name under 3 characters itself): no ':' and no '/', so an ARN (another account or region) is never a name
LEDGER_NAME_MAX = 255 - len(LEDGER_SUFFIX)
ATTR_NAME = re.compile(r"[A-Za-z0-9_.#$-]{1,255}")
STEP_FILE = re.compile(r"(\d{4})_([a-z0-9_]+)\.json")
PROJECTIONS = ("KEYS_ONLY", "INCLUDE")   # ALL doubles every write: the TABLE rule of the module check refuses it in the schema, and so is it here
ATTR_TYPES = ("S", "N", "B")
KEY_TYPES = ("HASH", "RANGE")


class MigrationError(Exception):
    pass


class MigrationRefused(MigrationError):
    """A destructive step without the explicit flag, or an edited history. Nothing was claimed."""


class Env:
    """Endpoint plus the injected time and randomness (a test passes fakes; the wall clock stamps leases, the retry module has its own clock)."""
    def __init__(self, endpoint=None, send=None, sleep=time.sleep, clock=time.time, rng=random.random):
        self.endpoint, self.sleep, self.clock = endpoint, sleep, clock
        self.kw = dict(endpoint=endpoint, send=send, sleep=sleep, rng=rng)


def s(v):
    return {"S": v}


def n(v):
    return {"N": str(int(v))}


def step_files(st):
    """Files a step applies besides its own JSON: they belong to its fingerprint."""
    return {os.path.basename(SCHEMA_PATH): SCHEMA_PATH} if st["action"] == "apply_schema" else {}


def fingerprint(st):
    """(checksum, {file name: sha256}): the checksum covers the step JSON and every file it references, sorted."""
    files = {}
    for name, path in sorted(step_files(st).items()):
        try:
            with open(path, "rb") as f:
                files[name] = hashlib.sha256(f.read()).hexdigest()
        except OSError as e:
            raise MigrationError("step %s (%s): the file it applies cannot be read: %s (%s)" % (st["step"], st["name"], name, e.strerror or type(e).__name__)) from None
    body = json.dumps({"step": st, "files": files}, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(body.encode("utf-8")).hexdigest(), files


def _strict_pairs(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError("duplicate key %r" % k)
        out[k] = v
    return out


def _refuse_constant(name):
    raise ValueError("%s is not a JSON number this runner accepts" % name)


def _int(text):
    if len(text) > 15:
        raise ValueError("an integer of %d digits" % len(text))
    return int(text)


def _float(text):
    raise ValueError("a non-integer number (%s): no migration parameter is one" % text)


def parse_step_bytes(raw, label):
    """Strict JSON of one step file: UTF-8 only (no BOM, no UTF-16), no duplicate key, no NaN / Infinity, no float, no integer past 15 digits, bounded size and depth."""
    if len(raw) > MAX_STEP_BYTES:
        raise MigrationRefused("%s: larger than %d bytes" % (label, MAX_STEP_BYTES))
    try:
        text = raw.decode("utf-8")
        return json.loads(text, object_pairs_hook=_strict_pairs, parse_constant=_refuse_constant, parse_int=_int, parse_float=_float)
    except RecursionError:
        raise MigrationRefused("%s: nested too deeply" % label) from None
    except ValueError as e:   # JSONDecodeError and UnicodeDecodeError
        raise MigrationError("%s: the step file cannot be read as strict JSON: %s" % (label, e)) from None


def _exact(d, keys, what, optional=()):
    if not isinstance(d, dict) or not set(keys) <= set(d) <= set(keys) | set(optional):
        raise MigrationRefused("%s: keys must be exactly %s%s" % (what, sorted(keys), " (optional: %s)" % sorted(optional) if optional else ""))


def _name(v, rx, what):
    if not isinstance(v, str) or not rx.fullmatch(v):
        raise MigrationRefused("%s: %r is not a valid name (%s)" % (what, v, rx.pattern))


def _attr_defs(defs, what):
    if not isinstance(defs, list) or not 1 <= len(defs) <= 20:
        raise MigrationRefused("%s: attribute_definitions is a list of 1 to 20 entries" % what)
    names = []
    for d in defs:
        _exact(d, ("AttributeName", "AttributeType"), what + " attribute definition")
        _name(d["AttributeName"], ATTR_NAME, what)
        if d["AttributeType"] not in ATTR_TYPES:
            raise MigrationRefused("%s: AttributeType must be one of %s" % (what, ATTR_TYPES))
        names.append(d["AttributeName"])
    if len(set(names)) != len(names):
        raise MigrationRefused("%s: an attribute is defined twice" % what)
    return set(names)


def _key_schema(ks, what):
    if not isinstance(ks, list) or not 1 <= len(ks) <= 2:
        raise MigrationRefused("%s: a key schema is one HASH key, optionally a RANGE key" % what)
    for i, k in enumerate(ks):
        _exact(k, ("AttributeName", "KeyType"), what + " key")
        _name(k["AttributeName"], ATTR_NAME, what)
        if k["KeyType"] != KEY_TYPES[i]:
            raise MigrationRefused("%s: key %d must be %s" % (what, i, KEY_TYPES[i]))
    if len({k["AttributeName"] for k in ks}) != len(ks):
        raise MigrationRefused("%s: the same attribute is both keys" % what)
    return {k["AttributeName"] for k in ks}


def _gsi_def(g, what):
    _exact(g, ("IndexName", "KeySchema", "Projection"), what + " gsi")
    _name(g["IndexName"], TABLE_NAME, what + " IndexName")
    keys = _key_schema(g["KeySchema"], what + " gsi")
    p = g["Projection"]
    _exact(p, ("ProjectionType",), what + " Projection", optional=("NonKeyAttributes",))
    if p["ProjectionType"] not in PROJECTIONS:
        raise MigrationRefused("%s: a projection is KEYS_ONLY or INCLUDE (ALL doubles every write), got %r" % (what, p["ProjectionType"]))
    nk = p.get("NonKeyAttributes")
    if (p["ProjectionType"] == "INCLUDE") != (nk is not None):
        raise MigrationRefused("%s: NonKeyAttributes belong to an INCLUDE projection and only to it" % what)
    if nk is not None:
        if not isinstance(nk, list) or not 1 <= len(nk) <= 20 or len(set(map(str, nk))) != len(nk):
            raise MigrationRefused("%s: NonKeyAttributes is 1 to 20 distinct names" % what)
        for a in nk:
            _name(a, ATTR_NAME, what + " NonKeyAttributes")
    return keys


def validate_params(action, params, label="step"):
    """THE closed world of a step's parameters, per action: exact keys, every name in its grammar, every enum in its list. A key it does not name is refused, whatever the service would do with it."""
    if action == "apply_schema":
        _exact(params, (), label + " apply_schema params")
    elif action == "create_table":
        _exact(params, ("key_schema", "attribute_definitions"), label + " create_table params", optional=("billing_mode",))
        if params.get("billing_mode", "PAY_PER_REQUEST") != "PAY_PER_REQUEST":
            raise MigrationRefused("%s: create_table creates an on-demand table (no capacity is ever sent); billing_mode is PAY_PER_REQUEST" % label)
        if _key_schema(params["key_schema"], label) != _attr_defs(params["attribute_definitions"], label):
            raise MigrationRefused("%s: attribute_definitions must define exactly the key attributes" % label)
    elif action == "create_gsi":
        _exact(params, ("gsi", "attribute_definitions"), label + " create_gsi params")
        keys = _gsi_def(params["gsi"], label)
        if not keys <= _attr_defs(params["attribute_definitions"], label):
            raise MigrationRefused("%s: attribute_definitions must define every attribute of the index key" % label)
    elif action == "delete_gsi":
        _exact(params, ("index_name",), label + " delete_gsi params")
        _name(params["index_name"], TABLE_NAME, label + " index_name")
    else:
        raise MigrationRefused("%s: unknown action %r" % (label, action))


def validate_step(st, fname):
    """ONE validation of one step document against its file name: the loader (apply time) and the module check both call this."""
    m = STEP_FILE.fullmatch(fname)
    if not m:
        raise MigrationRefused("%s: a step file is NNNN_name.json" % fname)
    if not isinstance(st, dict):
        raise MigrationRefused("%s: a step file holds one JSON object" % fname)
    if set(st) != STEP_KEYS or st["step"] != m.group(1):
        raise MigrationRefused("%s: keys must be exactly %s and `step` must equal the file number" % (fname, sorted(STEP_KEYS)))
    if st["name"] != m.group(2):
        raise MigrationRefused("%s: `name` must equal the name in the file name (%r)" % (fname, m.group(2)))
    if not isinstance(st["action"], str) or st["action"] not in ACTIONS:
        raise MigrationRefused("%s: unknown action %r" % (fname, st["action"]))
    if st["destructive"] is not (st["action"] in DESTRUCTIVE_ACTIONS):
        raise MigrationRefused("%s: `destructive` must be %s for action %s" % (fname, st["action"] in DESTRUCTIVE_ACTIONS, st["action"]))
    validate_params(st["action"], st["params"], fname)


def check_table(table):
    """A table NAME, never an ARN (another account or region), never longer than its ledger name allows."""
    if not isinstance(table, str) or not TABLE_NAME.fullmatch(table) or len(table) > LEDGER_NAME_MAX:
        raise MigrationRefused("table %r is not a table name: %s, at most %d characters (an ARN is never a name)" % (table, TABLE_NAME.pattern, LEDGER_NAME_MAX))


def load_steps(directory):
    """Reads the step files: every entry of the directory is a regular, non-symlink file named NNNN_name.json (anything else is REFUSED, never skipped), at least one,
    numbered from 0001 with no gap, strict JSON, and each one valid by validate_step."""
    try:
        entries = sorted(os.listdir(directory))
    except OSError as e:
        raise MigrationError("%s: the migrations directory cannot be listed: %s" % (directory, e.strerror or type(e).__name__)) from None
    if not entries:
        raise MigrationError("%s: the migrations directory holds no step file" % directory)
    steps = []
    for i, f in enumerate(entries, 1):
        m = STEP_FILE.fullmatch(f)
        path = os.path.join(directory, f)
        if not m:
            raise MigrationRefused("%s: a step file is NNNN_name.json (every entry of the directory is one; nothing is skipped)" % f)
        if int(m.group(1)) != i:
            raise MigrationRefused("%s: step numbers start at 0001 and have no gap (expected %04d)" % (f, i))
        try:
            if os.path.islink(path) or not os.path.isfile(path):
                raise MigrationRefused("%s: a step file is a regular file, not a symlink or a directory" % f)
            with open(path, "rb") as fh:
                raw = fh.read(MAX_STEP_BYTES + 1)
        except OSError as e:
            raise MigrationError("%s: the step file cannot be read: %s" % (f, e.strerror or type(e).__name__)) from None
        st = parse_step_bytes(raw, f)
        validate_step(st, f)
        steps.append(st)
    return steps


def _describe(table, env):
    return call_with_retry("DescribeTable", {"TableName": table}, **env.kw)["Table"]


def _exists(table, env):
    try:
        _describe(table, env)
        return True
    except DdbError as e:
        if e.code != "ResourceNotFoundException":
            raise
        return False


def _wait(table, env, ready, what):
    """Polls DescribeTable until ready(description) is true; GSI_WAIT_ATTEMPTS polls at most, then raises (never an unbounded wait)."""
    for _ in range(GSI_WAIT_ATTEMPTS):
        d = _describe(table, env)
        if ready(d):
            return d
        env.sleep(GSI_WAIT_DELAY_S)
    raise MigrationError("%s: not reached after %d polls of %ss" % (what, GSI_WAIT_ATTEMPTS, GSI_WAIT_DELAY_S))


def _gsi(d, name):
    return [g for g in d.get("GlobalSecondaryIndexes", []) if g["IndexName"] == name]


def _active(d):
    return d["TableStatus"] == "ACTIVE" and all(g.get("IndexStatus", "ACTIVE") == "ACTIVE" for g in d.get("GlobalSecondaryIndexes", []))


def act_apply_schema(params, table, env):
    import apply_tables
    schema = apply_tables.load(SCHEMA_PATH)
    if schema.get("table_name") != table:
        raise MigrationRefused("apply_schema acts on the table of the schema file (%r), not on the target table %r: a ledger for one table must never record the definition of another" % (schema.get("table_name"), table))
    try:
        apply_tables.apply(schema, env.endpoint)
    except SystemExit as e:   # apply_tables refuses with SystemExit; here it is an ordinary failure the runner reports and releases the claim for (REFUSED: ... stays a refusal)
        if str(e).startswith("REFUSED"):
            raise MigrationRefused(str(e)) from None
        raise MigrationError(str(e)) from None


def act_create_table(params, table, env):
    if not _exists(table, env):
        try:
            call_with_retry("CreateTable", {"TableName": table, "KeySchema": params["key_schema"], "AttributeDefinitions": params["attribute_definitions"],
                                            "BillingMode": params.get("billing_mode", "PAY_PER_REQUEST")}, idempotent=True, **env.kw)   # a repeat answers ResourceInUse, handled below
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # another runner created it first: fine; anything else is real
    d = _wait(table, env, _active, "table %s ACTIVE" % table)
    if "KeySchema" in d and d["KeySchema"] != params["key_schema"]:
        raise MigrationError("table %s exists with another key schema %s than the step's %s: a key schema is immutable, a table of another shape is not a converge" % (table, d["KeySchema"], params["key_schema"]))


def act_create_gsi(params, table, env):
    g = params["gsi"]
    live = _gsi(_describe(table, env), g["IndexName"])
    if live:
        _same_index(live[0], g)
    else:
        call_with_retry("UpdateTable", {"TableName": table, "AttributeDefinitions": params["attribute_definitions"], "GlobalSecondaryIndexUpdates": [{"Create": g}]}, **env.kw)
    _wait(table, env, lambda d: bool(_gsi(d, g["IndexName"])) and _active(d), "index %s ACTIVE" % g["IndexName"])


def _same_index(live, want):
    """An index of that name already exists: it is a converge only when it IS the step's index (key schema and projection type, whenever the description carries them)."""
    if ("KeySchema" in live and live["KeySchema"] != want["KeySchema"]) or ("Projection" in live and live["Projection"].get("ProjectionType") != want["Projection"]["ProjectionType"]):
        raise MigrationError("index %s exists with another definition (%s / %s) than the step's (%s / %s)" % (
            want["IndexName"], live.get("KeySchema"), live.get("Projection"), want["KeySchema"], want["Projection"]))


def act_delete_gsi(params, table, env):
    name = params["index_name"]
    live = _gsi(_describe(table, env), name)
    if live and live[0].get("IndexStatus") != "DELETING":   # already DELETING: a first run sent the delete; a second one is refused while it is in flight, so only wait
        call_with_retry("UpdateTable", {"TableName": table, "GlobalSecondaryIndexUpdates": [{"Delete": {"IndexName": name}}]}, **env.kw)
    _wait(table, env, lambda d: not _gsi(d, name) and _active(d), "index %s gone" % name)


ACTION_FUNCS = {"apply_schema": act_apply_schema, "create_table": act_create_table, "create_gsi": act_create_gsi, "delete_gsi": act_delete_gsi}


def ensure_ledger(table, env):
    name = table + LEDGER_SUFFIX
    if not _exists(name, env):
        try:
            call_with_retry("CreateTable", {"TableName": name, "KeySchema": [{"AttributeName": "step_id", "KeyType": "HASH"}],
                                            "AttributeDefinitions": [{"AttributeName": "step_id", "AttributeType": "S"}], "BillingMode": "PAY_PER_REQUEST"}, idempotent=True, **env.kw)
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # two runners creating the ledger at once: the loser carries on
    d = _wait(name, env, _active, "ledger table %s ACTIVE" % name)
    if "KeySchema" in d and d["KeySchema"] != [{"AttributeName": "step_id", "KeyType": "HASH"}]:
        raise MigrationRefused("%s exists but is not a migration ledger (key schema %s): a table of another shape is never written to" % (name, d["KeySchema"]))
    return name


def _record(ledger, step_id, env):
    return call_with_retry("GetItem", {"TableName": ledger, "Key": {"step_id": s(step_id)}, "ConsistentRead": True}, **env.kw).get("Item")


def _mine(rec, token):
    return bool(rec) and rec.get("claim_token", {}).get("S") == token


def _landed_unknown(e):
    """A ledger write that ran out of budget on an ambiguous error (a 500, a reset, a socket timeout) may have landed: its caller reads the record back,
    as it does after a failed condition on a retried write."""
    return isinstance(e, BudgetExhausted) and e.ambiguous


def _claim(ledger, st, runner, env):
    """The claim token when this runner now holds the step, else None (someone else holds it, or it is already applied)."""
    now, token = env.clock(), uuid.uuid4().hex
    checksum, files = fingerprint(st)
    try:
        call_with_retry("PutItem", {"TableName": ledger, "Item": {"step_id": s(st["step"]), "name": s(st["name"]), "checksum": s(checksum), "files": s(json.dumps(files, sort_keys=True)),
                                                                   "state": s("STARTED"), "runner": s(runner), "claim_token": s(token), "lease_until": n(now + LEASE_S)},
                                    "ConditionExpression": "attribute_not_exists(step_id) OR (#st = :started AND lease_until < :now)",
                                    "ExpressionAttributeNames": {"#st": "state"}, "ExpressionAttributeValues": {":started": s("STARTED"), ":now": n(now)}},
                        idempotent=True, **env.kw)
        return token
    except DdbError as e:
        if e.code != "ConditionalCheckFailedException" and not _landed_unknown(e):
            raise
        rec = _record(ledger, st["step"], env)   # our first attempt may have landed behind a lost response
        if _mine(rec, token):
            return token
        if not rec and _landed_unknown(e):
            raise   # nothing there after an uncertain write proves nothing (no read-after-write promise): not `busy`, the failure itself
        return None


def _lost(st):
    return MigrationError("step %s: this runner lost its claim before applying (lease expired or another runner took over); nothing was applied" % st["step"])


def _renew(ledger, st, token, env):
    """Extends OUR live claim to a full lease term; refused (MigrationError) when the token is not the holder's, the step is not STARTED or the lease is already over."""
    now = env.clock()
    new = now + LEASE_S
    try:
        call_with_retry("UpdateItem", {"TableName": ledger, "Key": {"step_id": s(st["step"])}, "UpdateExpression": "SET lease_until = :newlease",
                                       "ConditionExpression": "claim_token = :tok AND #st = :started AND lease_until > :now", "ExpressionAttributeNames": {"#st": "state"},
                                       "ExpressionAttributeValues": {":newlease": n(new), ":started": s("STARTED"), ":tok": s(token), ":now": n(now)}}, idempotent=True, **env.kw)
    except DdbError as e:
        if e.code != "ConditionalCheckFailedException" and not _landed_unknown(e):
            raise
        rec = _record(ledger, st["step"], env)   # our first attempt may have landed behind a lost response
        if not (_mine(rec, token) and rec["state"]["S"] == "STARTED" and int(rec["lease_until"]["N"]) >= new):
            if _landed_unknown(e) and _mine(rec, token) and rec["state"]["S"] == "STARTED":
                raise   # still ours and not extended: the renewal did not land, which is the failure itself, not a lost claim
            raise _lost(st) from None


def _still_mine(ledger, st, token, env):
    """The check just before the action: still our claim, and a lease that outlasts the action's own bound (a shorter one is renewed first, conditional on the token)."""
    rec = _record(ledger, st["step"], env)
    left = int(rec["lease_until"]["N"]) - env.clock() if _mine(rec, token) and rec["state"]["S"] == "STARTED" else 0
    if left <= 0:
        raise _lost(st)
    if left <= ACTION_BOUND_S:
        _renew(ledger, st, token, env)


def _release(ledger, st, token, env):
    """Ends our lease at once so the next run does not wait for it; a failure here must never hide the error that led to it."""
    try:
        call_with_retry("UpdateItem", {"TableName": ledger, "Key": {"step_id": s(st["step"])}, "UpdateExpression": "SET lease_until = :zero",
                                       "ConditionExpression": "claim_token = :tok AND #st = :started", "ExpressionAttributeNames": {"#st": "state"},
                                       "ExpressionAttributeValues": {":zero": n(0), ":started": s("STARTED"), ":tok": s(token)}}, idempotent=True, **env.kw)
    except DdbError as e:
        if e.code == "ConditionalCheckFailedException":
            return   # not our STARTED claim any more (someone else's, or already recorded): nothing of ours to release
        print("migrate: step %s: could not release the claim (%s); it expires by its lease (%d s)" % (st["step"], e, LEASE_S), file=sys.stderr)


def _finish(ledger, st, token, env):
    try:
        call_with_retry("UpdateItem", {"TableName": ledger, "Key": {"step_id": s(st["step"])}, "UpdateExpression": "SET #st = :applied, applied_at = :at",
                                       "ConditionExpression": "claim_token = :tok AND #st = :started", "ExpressionAttributeNames": {"#st": "state"},
                                       "ExpressionAttributeValues": {":applied": s("APPLIED"), ":started": s("STARTED"), ":tok": s(token), ":at": n(env.clock())}},
                        idempotent=True, **env.kw)
    except DdbError as e:
        if e.code != "ConditionalCheckFailedException" and not _landed_unknown(e):
            raise
        rec = _record(ledger, st["step"], env)
        if _mine(rec, token) and rec["state"]["S"] == "APPLIED":
            return   # our record landed behind a lost response
        if _landed_unknown(e) and _mine(rec, token) and rec["state"]["S"] == "STARTED":
            raise   # still ours and not recorded: the write did not land, which is the failure itself, not a lost claim
        raise MigrationError("step %s: this runner lost its claim before it could record it (lease expired, another runner took over)" % st["step"]) from None


def _check_row(sid, rec):
    """A ledger row this runner did not write (a hand edit, another tool) is refused by name: a missing or unknown state, a row without checksum or claim token."""
    if rec is None:
        return
    st = rec.get("state", {}).get("S") if isinstance(rec.get("state"), dict) else None
    if st not in ("STARTED", "APPLIED") or not isinstance(rec.get("checksum", {}).get("S"), str) or not isinstance(rec.get("claim_token", {}).get("S"), str):
        raise MigrationRefused("the ledger row for step %s is not one this runner wrote (state %r, checksum and claim token required): fix or remove it by hand, the runner will not guess" % (sid, st))


def _changed(rec, st):
    """Why a recorded step no longer matches: the file names whose hash differs, or the step itself."""
    checksum, files = fingerprint(st)
    if rec["checksum"]["S"] == checksum:
        return None
    old = json.loads(rec.get("files", {}).get("S", "{}"))
    names = sorted(k for k in set(old) | set(files) if old.get(k) != files.get(k))
    return "file(s) %s changed" % ", ".join(names) if names else "the step definition changed"


def run(steps, table, runner, *, allow_destructive=False, env=None, actions=None, on_claimed=None):
    """Applies every pending step in order; returns [(step, 'applied'|'skipped'|'busy')]. on_claimed(step) is a test hook between claim and apply."""
    env, actions = env or Env(), actions or ACTION_FUNCS
    check_table(table)
    ledger = ensure_ledger(table, env)
    recorded = {st["step"]: _record(ledger, st["step"], env) for st in steps}
    for sid, rec in recorded.items():
        _check_row(sid, rec)
    for st in steps:
        rec = recorded[st["step"]]
        why = _changed(rec, st) if rec and rec["state"]["S"] == "APPLIED" else None
        if why:
            raise MigrationRefused("step %s was applied with other content (%s): a history is edited by adding a step, never by changing one" % (st["step"], why))
    extra = "%04d" % (len(steps) + 1)
    extra_rec = _record(ledger, extra, env)
    _check_row(extra, extra_rec)
    if extra_rec:
        raise MigrationRefused("the ledger holds step %s but there is no step file for it: a step file was deleted, history is never deleted" % extra)
    pending = [st for st in steps if not (recorded[st["step"]] and recorded[st["step"]]["state"]["S"] == "APPLIED")]
    for st in pending:   # the same validation the loader ran, again at the point of use: a step handed to run() directly is no looser than one read from a file
        validate_step(st, "%s_%s.json" % (st["step"], st["name"]))
    bad = [st["step"] for st in pending if st["destructive"]]
    if bad and not allow_destructive:
        raise MigrationRefused("destructive step(s) %s pending: pass allow_destructive (--allow-destructive) to run them; nothing was applied" % bad)
    out = []
    for st in steps:
        rec = _record(ledger, st["step"], env)
        if rec and rec["state"]["S"] == "APPLIED":
            out.append((st["step"], "skipped"))
            continue
        token = _claim(ledger, st, runner, env)
        if not token:
            rec = _record(ledger, st["step"], env)
            out.append((st["step"], "skipped" if rec and rec["state"]["S"] == "APPLIED" else "busy"))
            if out[-1][1] == "busy":
                break
            continue
        try:
            if on_claimed:
                on_claimed(st["step"])
            _still_mine(ledger, st, token, env)
            actions[st["action"]](st["params"], table, env)
        except Exception:
            _release(ledger, st, token, env)
            raise
        try:
            _finish(ledger, st, token, env)
        except Exception:
            # The action is APPLIED but not recorded. Release the claim (conditional on our token, as after a failed action) so the next runner claims at
            # once instead of after the lease, re-runs the action and records it. That converges because every action looks at the real table first (create_table
            # and apply_schema: exists or ResourceInUse; create_gsi / delete_gsi: index present, absent or already DELETING), so a second run repeats no write that
            # landed. One started while the table is still UPDATING can have a write refused (ResourceInUse): it fails loudly, is never retried blindly, and a
            # later run converges.
            # _release never raises: the finish error stays the one raised.
            _release(ledger, st, token, env)
            raise
        out.append((st["step"], "applied"))
    return out


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    endpoint, directory, table, runner, allow = None, os.path.join(here, "..", "migrations"), None, "runner-%s" % uuid.uuid4().hex[:8], False
    i = 1
    while i < len(argv):
        if argv[i] == "--allow-destructive":
            allow = True; i += 1
        elif argv[i] in ("--endpoint", "--dir", "--table", "--runner") and i + 1 < len(argv):
            v = argv[i + 1]
            endpoint, directory, table, runner = (v, directory, table, runner) if argv[i] == "--endpoint" else (endpoint, v, table, runner) if argv[i] == "--dir" \
                else (endpoint, directory, v, runner) if argv[i] == "--table" else (endpoint, directory, table, v)
            i += 2
        else:
            print("usage: migrate.py [--endpoint URL] [--dir DIR] [--table NAME] [--runner ID] [--allow-destructive]", file=sys.stderr); return EXIT_USAGE
    try:
        problem = ddb.endpoint_problem(endpoint or ddb.ENDPOINT)
        if problem:
            raise MigrationRefused("endpoint: " + problem)
        if table is None:
            try:
                with open(SCHEMA_PATH, encoding="utf-8") as f:
                    table = json.load(f)["table_name"]
            except (OSError, ValueError, KeyError, TypeError) as e:   # the schema file the default table name comes from: unreadable or not a schema
                raise MigrationError("the schema file %s cannot give the table name: %s: %s" % (os.path.basename(SCHEMA_PATH), type(e).__name__, e)) from None
        check_table(table)
        for step, outcome in run(load_steps(directory), table, runner, allow_destructive=allow, env=Env(endpoint=endpoint)):
            print("%s %s" % (step, outcome))
    except MigrationRefused as e:   # the content is refused (a rule, a destructive step without its flag, an edited history): exit 1
        print("REFUSED: %s" % e, file=sys.stderr)
        return EXIT_REFUSED
    except MigrationError as e:     # the run could not finish (unreadable or malformed input, an action that failed): exit 3, never the same code as a refusal
        print("FAILED: %s" % e, file=sys.stderr)
        return EXIT_FAILED
    except (DdbError, *retry.TRANSPORT_ERRORS) as e:   # a service error, a BudgetExhausted (names the call, the attempts and the last error) or a transport error nobody could retry: one line, never a traceback
        print("FAILED: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return EXIT_FAILED
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
