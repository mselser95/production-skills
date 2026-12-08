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


def load_steps(directory):
    """Reads the step files: strict keys, a name that matches its number, no gap from 0001, a known action, a destructive flag that matches the action."""
    files = sorted(f for f in os.listdir(directory) if f.endswith(".json"))
    steps = []
    for i, f in enumerate(files, 1):
        m = re.fullmatch(r"(\d{4})_[a-z0-9_]+\.json", f)
        if not m:
            raise MigrationError("%s: a step file is NNNN_name.json" % f)
        if int(m.group(1)) != i:
            raise MigrationError("%s: step numbers start at 0001 and have no gap (expected %04d)" % (f, i))
        try:
            with open(os.path.join(directory, f), encoding="utf-8") as fh:
                st = json.load(fh)
        except (OSError, ValueError) as e:   # ValueError covers JSONDecodeError and UnicodeDecodeError
            raise MigrationError("%s: the step file cannot be read as JSON: %s" % (f, e)) from None
        if not isinstance(st, dict):
            raise MigrationError("%s: a step file holds one JSON object" % f)
        if set(st) != STEP_KEYS or st["step"] != m.group(1):
            raise MigrationError("%s: keys must be exactly %s and `step` must equal the file number" % (f, sorted(STEP_KEYS)))
        if st["action"] not in ACTIONS:
            raise MigrationError("%s: unknown action %r" % (f, st["action"]))
        if st["destructive"] is not (st["action"] in DESTRUCTIVE_ACTIONS):
            raise MigrationError("%s: `destructive` must be %s for action %s" % (f, st["action"] in DESTRUCTIVE_ACTIONS, st["action"]))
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
    try:
        apply_tables.apply(apply_tables.load(SCHEMA_PATH), env.endpoint)
    except SystemExit as e:   # apply_tables refuses with SystemExit; here it is an ordinary failure the runner reports (FAILED:) and releases the claim for
        raise MigrationError(str(e)) from None


def act_create_table(params, table, env):
    if not _exists(table, env):
        try:
            call_with_retry("CreateTable", {"TableName": table, "KeySchema": params["key_schema"], "AttributeDefinitions": params["attribute_definitions"],
                                            "BillingMode": params.get("billing_mode", "PAY_PER_REQUEST")}, **env.kw)
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # another runner created it first: fine; anything else is real
    _wait(table, env, _active, "table %s ACTIVE" % table)


def act_create_gsi(params, table, env):
    g = params["gsi"]
    if not _gsi(_describe(table, env), g["IndexName"]):
        call_with_retry("UpdateTable", {"TableName": table, "AttributeDefinitions": params["attribute_definitions"], "GlobalSecondaryIndexUpdates": [{"Create": g}]}, **env.kw)
    _wait(table, env, lambda d: bool(_gsi(d, g["IndexName"])) and _active(d), "index %s ACTIVE" % g["IndexName"])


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
                                            "AttributeDefinitions": [{"AttributeName": "step_id", "AttributeType": "S"}], "BillingMode": "PAY_PER_REQUEST"}, **env.kw)
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # two runners creating the ledger at once: the loser carries on
    _wait(name, env, _active, "ledger table %s ACTIVE" % name)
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
    ledger = ensure_ledger(table, env)
    recorded = {st["step"]: _record(ledger, st["step"], env) for st in steps}
    for st in steps:
        rec = recorded[st["step"]]
        why = _changed(rec, st) if rec and rec["state"]["S"] == "APPLIED" else None
        if why:
            raise MigrationRefused("step %s was applied with other content (%s): a history is edited by adding a step, never by changing one" % (st["step"], why))
    extra = "%04d" % (len(steps) + 1)
    if _record(ledger, extra, env):
        raise MigrationRefused("the ledger holds step %s but there is no step file for it: a step file was deleted, history is never deleted" % extra)
    pending = [st for st in steps if not (recorded[st["step"]] and recorded[st["step"]]["state"]["S"] == "APPLIED")]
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
            print("usage: migrate.py [--endpoint URL] [--dir DIR] [--table NAME] [--runner ID] [--allow-destructive]", file=sys.stderr); return 2
    if table is None:
        with open(SCHEMA_PATH, encoding="utf-8") as f:
            table = json.load(f)["table_name"]
    try:
        for step, outcome in run(load_steps(directory), table, runner, allow_destructive=allow, env=Env(endpoint=endpoint)):
            print("%s %s" % (step, outcome))
    except MigrationError as e:
        print("REFUSED: %s" % e if isinstance(e, MigrationRefused) else "FAILED: %s" % e, file=sys.stderr)
        return 1
    except (DdbError, *retry.TRANSPORT_ERRORS) as e:   # a service error, a BudgetExhausted (names the call, the attempts and the last error) or a transport error nobody could retry: one line, never a traceback
        print("FAILED: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
