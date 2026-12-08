#!/usr/bin/env python3
"""migrate.py [--endpoint URL] [--dir DIR] [--table NAME] [--runner ID] [--allow-destructive] - ordered, recorded table/index migrations. EMULATOR ONLY.

Steps live in dynamodb/migrations/NNNN_name.json (NNNN starts at 0001 and has no gap). A LEDGER TABLE (<table>_ledger, key step_id) holds one item
per step. Per step, in order:
  1. CLAIM    PutItem {state: STARTED, runner, lease_until} with a condition: no item yet, OR a STARTED item whose lease has expired.
              The condition is what stops two runners applying one step: the loser's put is rejected and it re-reads the item.
  2. APPLY    the action, written to be IDEMPOTENT (it looks at the real table first), because a crashed runner's step is re-run after its lease.
  3. RECORD   UpdateItem {state: APPLIED} with a condition runner = me AND state = STARTED; a runner that lost its lease learns it here.
A recorded step whose checksum differs from the file is REFUSED (a history is edited by adding a step, never by changing one).
A DESTRUCTIVE step (delete_gsi) refuses unless allow_destructive is set, and the refusal comes BEFORE any step of the run is claimed.
A step another runner holds ends this run as `busy` (the order is kept: step N+1 never runs while N is unfinished).
GSI creation and deletion WAIT for the index state with a bounded number of polls (GSI_WAIT_ATTEMPTS x GSI_WAIT_DELAY_S), then fail loudly.
Writes go through retry.call_with_retry; every ledger write carries a condition, so the retry contract allows retrying it.
"""
import hashlib
import json
import os
import random
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ddb import DdbError  # noqa: E402
from retry import call_with_retry  # noqa: E402

LEDGER_SUFFIX = "_ledger"
LEASE_S = 300
GSI_WAIT_ATTEMPTS = 60
GSI_WAIT_DELAY_S = 1.0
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


def checksum(step):
    return hashlib.sha256(json.dumps(step, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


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
        with open(os.path.join(directory, f), encoding="utf-8") as fh:
            st = json.load(fh)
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
    apply_tables.apply(apply_tables.load(SCHEMA_PATH), env.endpoint)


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
    if _gsi(_describe(table, env), name):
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


def _claim(ledger, st, runner, env):
    """True when this runner now holds the step; False when the condition refused (someone else holds it, or it is already applied)."""
    now = env.clock()
    try:
        call_with_retry("PutItem", {"TableName": ledger, "Item": {"step_id": s(st["step"]), "name": s(st["name"]), "checksum": s(checksum(st)), "state": s("STARTED"),
                                                                   "runner": s(runner), "lease_until": n(now + LEASE_S)},
                                    "ConditionExpression": "attribute_not_exists(step_id) OR (#st = :started AND lease_until < :now)",
                                    "ExpressionAttributeNames": {"#st": "state"}, "ExpressionAttributeValues": {":started": s("STARTED"), ":now": n(now)}}, **env.kw)
        return True
    except DdbError as e:
        if e.code != "ConditionalCheckFailedException":
            raise
        return False


def _finish(ledger, st, runner, env):
    try:
        call_with_retry("UpdateItem", {"TableName": ledger, "Key": {"step_id": s(st["step"])}, "UpdateExpression": "SET #st = :applied, applied_at = :at",
                                       "ConditionExpression": "runner = :me AND #st = :started", "ExpressionAttributeNames": {"#st": "state"},
                                       "ExpressionAttributeValues": {":applied": s("APPLIED"), ":started": s("STARTED"), ":me": s(runner), ":at": n(env.clock())}}, **env.kw)
    except DdbError as e:
        if e.code != "ConditionalCheckFailedException":
            raise
        raise MigrationError("step %s: this runner lost its claim before it could record it (lease expired, another runner took over)" % st["step"]) from None


def run(steps, table, runner, *, allow_destructive=False, env=None, actions=None, on_claimed=None):
    """Applies every pending step in order; returns [(step, 'applied'|'skipped'|'busy')]. on_claimed(step) is a test hook between claim and apply."""
    env, actions = env or Env(), actions or ACTION_FUNCS
    ledger = ensure_ledger(table, env)
    recorded = {st["step"]: _record(ledger, st["step"], env) for st in steps}
    for st in steps:
        rec = recorded[st["step"]]
        if rec and rec["state"]["S"] == "APPLIED" and rec["checksum"]["S"] != checksum(st):
            raise MigrationRefused("step %s was applied with other content: a history is edited by adding a step, never by changing one" % st["step"])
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
        if not _claim(ledger, st, runner, env):
            rec = _record(ledger, st["step"], env)
            out.append((st["step"], "skipped" if rec and rec["state"]["S"] == "APPLIED" else "busy"))
            if out[-1][1] == "busy":
                break
            continue
        if on_claimed:
            on_claimed(st["step"])
        actions[st["action"]](st["params"], table, env)
        _finish(ledger, st, runner, env)
        out.append((st["step"], "applied"))
    return out


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    endpoint, directory, table, runner, allow = None, os.path.join(here, "..", "migrations"), None, "runner-%d" % os.getpid(), False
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
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
