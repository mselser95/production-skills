#!/usr/bin/env python3
"""dynamodb-migrations-test.py [--list | --hermetic | --only TEST]: the migration ledger (dynamodb/bootstrap/migrate.py).

Two kinds of test. HERMETIC ones (no emulator: a scripted fake client, an injected sleep) prove the loader, the bounded index wait and that every
ledger write carries its condition; the module selftest runs them. LIVE ones run against DynamoDB Local inside the compose network (DDB_ENDPOINT)
and prove the ledger behaves: order, recording, the two-runner race, lease takeover, the destructive flag, an edited history. Each interleaving is
built by hand (a hook between claim and apply); the threaded race asserts only an invariant that holds under every interleaving.
The emulator builds an index in about a second (CREATING is visible for that long, README "Probe series"): how long a real index takes to build, and what a build costs, is NOT shown here.
"""
import contextlib
import email.message
import io
import json
import os
import sys
import tempfile
import threading
import time
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "bootstrap"))
import ddb  # noqa: E402
import migrate  # noqa: E402
import retry  # noqa: E402
from ddb import DdbError, call  # noqa: E402

TESTS = []   # (function, live)


def test(live):
    def deco(fn):
        TESTS.append((fn, live))
        return fn
    return deco


def new_table():
    return "mig" + uuid.uuid4().hex[:10]


KEYS = {"key_schema": [{"AttributeName": "PK", "KeyType": "HASH"}], "attribute_definitions": [{"AttributeName": "PK", "AttributeType": "S"}]}
GSI_ATTRS = KEYS["attribute_definitions"] + [{"AttributeName": "G", "AttributeType": "S"}]
GSI = {"IndexName": "gsi_a", "KeySchema": [{"AttributeName": "G", "KeyType": "HASH"}], "Projection": {"ProjectionType": "KEYS_ONLY"}}


def step(num, name, action, params, destructive=False):
    return {"step": "%04d" % num, "name": name, "action": action, "destructive": destructive, "params": params}


def plan():
    return [step(1, "create", "create_table", dict(KEYS)),
            step(2, "add_g1", "create_gsi", {"gsi": GSI, "attribute_definitions": GSI_ATTRS}),
            step(3, "drop_g1", "delete_gsi", {"index_name": "gsi_a"}, destructive=True)]


def counting():
    """The real actions, each wrapped to count how many times it ran: the race tests assert on these counts."""
    seen = []
    acts = {}
    for k, f in migrate.ACTION_FUNCS.items():
        acts[k] = (lambda f_, k_: lambda params, table, env: (seen.append(k_), f_(params, table, env)))(f, k)
    return seen, acts


def ledger_state(table):
    out = {}
    for sid in ("0001", "0002", "0003"):
        it = call("GetItem", {"TableName": table + migrate.LEDGER_SUFFIX, "Key": {"step_id": {"S": sid}}, "ConsistentRead": True}).get("Item")
        if it:
            out[sid] = it["state"]["S"]
    return out


def has_index(table):
    return any(g["IndexName"] == "gsi_a" for g in call("DescribeTable", {"TableName": table})["Table"].get("GlobalSecondaryIndexes", []))


def raises(cls, fn):
    try:
        fn()
    except cls as e:
        return e
    raise AssertionError("expected %s" % cls.__name__)


@test(False)
def test_loader_refuses_gaps_bad_names_and_flag_mismatch():
    here = os.path.dirname(os.path.abspath(__file__))
    real = migrate.load_steps(os.path.join(here, "..", "..", "dynamodb", "migrations"))
    assert [x["step"] for x in real] == ["%04d" % i for i in range(1, len(real) + 1)] and real, "the shipped steps are 0001.. with no gap"

    def attempt(files):
        with tempfile.TemporaryDirectory() as d:
            for fname, doc in files.items():
                with open(os.path.join(d, fname), "w") as f:
                    json.dump(doc, f)
            return migrate.load_steps(d)
    a, c = step(1, "a", "create_table", KEYS), step(3, "c", "create_table", KEYS)
    assert len(attempt({"0001_a.json": a, "0002_b.json": step(2, "b", "create_table", KEYS)})) == 2
    assert "no gap" in str(raises(migrate.MigrationError, lambda: attempt({"0001_a.json": a, "0003_c.json": c})))
    assert "no gap" in str(raises(migrate.MigrationError, lambda: attempt({"0002_b.json": step(2, "b", "create_table", KEYS)})))
    raises(migrate.MigrationError, lambda: attempt({"0001_a.json": step(2, "a", "create_table", KEYS)}))                  # number differs from the file name
    raises(migrate.MigrationError, lambda: attempt({"0001_a.json": step(1, "a", "drop_everything", {})}))                  # unknown action
    raises(migrate.MigrationError, lambda: attempt({"0001_a.json": step(1, "a", "delete_gsi", {"index_name": "gsi_a"}, destructive=False)}))   # destructive step not declared
    raises(migrate.MigrationError, lambda: attempt({"first.json": a}))


class Fake:
    """A scripted client for the hermetic tests: records every request, answers DescribeTable from a settable description."""
    def __init__(self, describe):
        self.describe, self.sent, self.slept = describe, [], []

    def send(self, op, payload, endpoint=None, timeout=None):
        self.sent.append((op, payload))
        if op == "DescribeTable":
            return {"Table": self.describe(sum(1 for o, _ in self.sent if o == "DescribeTable"))}
        return {}


def table_desc(index_status):
    d = {"TableStatus": "ACTIVE", "GlobalSecondaryIndexes": []}
    if index_status:
        d["GlobalSecondaryIndexes"] = [{"IndexName": "gsi_a", "IndexStatus": index_status}]
    return d


@test(False)
def test_index_wait_is_bounded():
    never = Fake(lambda k: table_desc("CREATING") if k > 1 else table_desc(None))
    env = migrate.Env(send=never.send, sleep=never.slept.append)
    e = raises(migrate.MigrationError, lambda: migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "t", env))
    assert "not reached" in str(e)
    assert never.slept == [migrate.GSI_WAIT_DELAY_S] * migrate.GSI_WAIT_ATTEMPTS, "exactly GSI_WAIT_ATTEMPTS bounded polls, got %d" % len(never.slept)
    assert sum(1 for o, _ in never.sent if o == "DescribeTable") == 1 + migrate.GSI_WAIT_ATTEMPTS
    soon = Fake(lambda k: table_desc(None) if k == 1 else table_desc("CREATING") if k <= 4 else table_desc("ACTIVE"))
    migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "t", migrate.Env(send=soon.send, sleep=soon.slept.append))
    assert len(soon.slept) == 3 and any(o == "UpdateTable" for o, _ in soon.sent), "waits through CREATING, then returns"
    gone = Fake(lambda k: table_desc("DELETING"))
    raises(migrate.MigrationError, lambda: migrate.act_delete_gsi({"index_name": "gsi_a"}, "t", migrate.Env(send=gone.send, sleep=gone.slept.append)))
    assert len(gone.slept) == migrate.GSI_WAIT_ATTEMPTS


class InUseFake(Fake):
    """Like Fake, but the named write operations answer ResourceInUseException (the service refuses a second change while one is in flight)."""
    def __init__(self, describe, refuse):
        super().__init__(describe)
        self.refuse = refuse

    def send(self, op, payload, endpoint=None, timeout=None):
        if op in self.refuse:
            self.sent.append((op, payload))
            raise DdbError("ResourceInUseException", "in flight", {})
        return super().send(op, payload, endpoint, timeout)


@test(False)
def test_a_rerun_while_the_table_is_still_updating_fails_loudly_and_converges_later():
    """create_gsi on a table that is UPDATING with the index absent: the one UpdateTable is refused, the error is raised (never retried blindly),
    and nothing else is written. A later run, with the index present, writes nothing and returns."""
    busy = InUseFake(lambda k: {"TableStatus": "UPDATING", "GlobalSecondaryIndexes": []}, {"UpdateTable"})
    e = raises(DdbError, lambda: migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "t", migrate.Env(send=busy.send, sleep=busy.slept.append)))
    assert e.code == "ResourceInUseException"
    assert [o for o, _ in busy.sent].count("UpdateTable") == 1, "an uncertain write is not retried blindly"
    later = Fake(lambda k: table_desc("ACTIVE"))
    migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "t", migrate.Env(send=later.send, sleep=later.slept.append))
    assert not any(o == "UpdateTable" for o, _ in later.sent), "the converged run writes nothing"


@test(False)
def test_a_rerun_while_the_index_is_deleting_waits_and_never_issues_a_second_delete():
    """delete_gsi with the index already DELETING (a first run sent the delete and died before recording): the run only waits for it to be gone."""
    states = {1: "DELETING", 2: "DELETING"}
    f = InUseFake(lambda k: table_desc(states[k]) if k in states else table_desc(None), {"UpdateTable"})
    migrate.act_delete_gsi({"index_name": "gsi_a"}, "t", migrate.Env(send=f.send, sleep=f.slept.append))
    assert not any(o == "UpdateTable" for o, _ in f.sent), "no second UpdateTable while the index is DELETING"
    assert len(f.slept) == 1, "waited through DELETING"


@test(False)
def test_create_table_answering_resource_in_use_is_a_converge_not_a_failure():
    """act_create_table and the ledger already treat ResourceInUse on CreateTable as 'another runner made it'; apply_tables (act_apply_schema)
    does the same, verifies the key schema and carries on."""
    import apply_tables
    schema = apply_tables.load(migrate.SCHEMA_PATH)
    name = schema["table_name"]
    made = {"TableName": name, "TableStatus": "ACTIVE", "KeySchema": schema["key_schema"], "GlobalSecondaryIndexes": [{"IndexName": g["IndexName"], "IndexStatus": "ACTIVE"} for g in schema["global_secondary_indexes"]],
            "DeletionProtectionEnabled": schema["deletion_protection"]}
    sent = []

    def fake_call(op, payload, endpoint=None, timeout=20):
        sent.append(op)
        if op == "DescribeTable":
            if "CreateTable" not in sent:
                raise DdbError("ResourceNotFoundException", "absent", {})
            return {"Table": made}
        if op == "CreateTable":
            raise DdbError("ResourceInUseException", "another runner", {})
        if op == "DescribeTimeToLive":
            return {"TimeToLiveDescription": {"TimeToLiveStatus": "ENABLED", "AttributeName": schema["ttl"]["attribute"]}}
        if op == "DescribeContinuousBackups":
            return {"ContinuousBackupsDescription": {"PointInTimeRecoveryDescription": {"PointInTimeRecoveryStatus": "ENABLED" if schema["point_in_time_recovery"] else "DISABLED"}}}
        return {}
    real, apply_tables.call = apply_tables.call, fake_call
    try:
        apply_tables.apply(schema, None)
        assert sent.count("CreateTable") == 1 and "UpdateTable" not in sent
        made["KeySchema"] = [{"AttributeName": "OTHER", "KeyType": "HASH"}]
        sent.clear()
        e = raises(SystemExit, lambda: apply_tables.apply(schema, None))
        assert "REFUSED" in str(e) and "key schema" in str(e), "a table another runner made with another key schema is refused"
    finally:
        apply_tables.call = real


@test(False)
def test_the_fingerprint_covers_the_files_a_step_references():
    with tempfile.TemporaryDirectory() as d:
        sp = os.path.join(d, "orders.table.json")
        old, migrate.SCHEMA_PATH = migrate.SCHEMA_PATH, sp
        try:
            st = step(1, "baseline", "apply_schema", {})
            open(sp, "w").write('{"v": 1}')
            c1, f1 = migrate.fingerprint(st)
            open(sp, "w").write('{"v": 2}')
            c2, f2 = migrate.fingerprint(st)
            assert c1 != c2 and list(f1) == ["orders.table.json"] and f1 != f2, "editing the applied file changes the step's fingerprint and names the file"
            assert migrate.fingerprint(step(1, "x", "create_table", dict(KEYS)))[1] == {}, "a step that applies no file has no file hashes"
        finally:
            migrate.SCHEMA_PATH = old


@test(False)
def test_a_missing_schema_file_or_a_step_that_is_not_json_is_a_clear_refusal():
    with tempfile.TemporaryDirectory() as d:
        old, migrate.SCHEMA_PATH = migrate.SCHEMA_PATH, os.path.join(d, "orders.table.json")     # the file does not exist
        try:
            e = raises(migrate.MigrationError, lambda: migrate.fingerprint(step(1, "baseline", "apply_schema", {})))
            assert "0001" in str(e) and "orders.table.json" in str(e), "the refusal names the step and the missing file: %s" % e
            open(migrate.SCHEMA_PATH, "w").write("{")                                          # exists, unreadable as a schema: still hashed as bytes
            migrate.fingerprint(step(1, "baseline", "apply_schema", {}))
        finally:
            migrate.SCHEMA_PATH = old
        for fname, body in (("0001_a.json", "{not json"), ("0001_b.json", ""), ("0001_c.json", "[1, 2]")):
            for f in os.listdir(d):
                os.remove(os.path.join(d, f))
            open(os.path.join(d, fname), "w").write(body)
            e = raises(migrate.MigrationError, lambda: migrate.load_steps(d))
            assert fname in str(e), "the refusal names the step file: %s" % e


class LedgerFake(Fake):
    """A scripted client with a model of the two conditions that matter: a put fails when the item exists, an update fails unless the claim token matches
    a STARTED item. faults[op] is a list of (landed, exception): the request is applied first when landed is true, then the exception is raised."""
    def __init__(self, faults=None):
        super().__init__(lambda k: table_desc(None))
        self.items, self.faults = {}, faults or {}

    def send(self, op, payload, endpoint=None, timeout=None):
        q = self.faults.get(op)
        if q:
            landed, exc = q.pop(0)
            self.sent.append((op, payload))
            if landed:
                self.apply(op, payload)
            raise exc
        self.sent.append((op, payload))
        return self.apply(op, payload)

    def apply(self, op, payload):
        if op == "DescribeTable":
            return {"Table": self.describe(1)}
        k = payload.get("Key", {}).get("step_id", {}).get("S") or payload.get("Item", {}).get("step_id", {}).get("S")
        if op == "GetItem":
            return {"Item": self.items[k]} if k in self.items else {}
        if op == "PutItem":
            old = self.items.get(k)
            if old and not (old["state"]["S"] == "STARTED" and int(old["lease_until"]["N"]) < int(payload["ExpressionAttributeValues"][":now"]["N"])):
                raise DdbError("ConditionalCheckFailedException", "exists", {})
            self.items[k] = payload["Item"]
            return {}
        if op == "UpdateItem":
            it, v = self.items.get(k), payload["ExpressionAttributeValues"]
            if not it or it["state"]["S"] != "STARTED" or it.get("claim_token") != v.get(":tok"):
                raise DdbError("ConditionalCheckFailedException", "not yours", {})
            if ":newlease" in v and int(it["lease_until"]["N"]) <= int(v[":now"]["N"]):
                raise DdbError("ConditionalCheckFailedException", "lease already over", {})
            it["state"] = v[":applied"] if ":applied" in v else it["state"]
            if ":newlease" in v:
                it["lease_until"] = v[":newlease"]
            if ":zero" in v:
                it["lease_until"] = v[":zero"]
            return {}
        return {}


def ledger_env(fk):
    return migrate.Env(send=fk.send, sleep=fk.slept.append, clock=lambda: 1000)


@test(False)
def test_every_ledger_write_carries_a_condition():
    fk = LedgerFake()
    out = migrate.run([step(1, "a", "create_table", KEYS)], "t", "r1", env=ledger_env(fk), actions={"create_table": lambda p, t, e: None})
    assert out == [("0001", "applied")], out
    writes = [(o, p) for o, p in fk.sent if o in ("PutItem", "UpdateItem")]
    assert [o for o, _ in writes] == ["PutItem", "UpdateItem"], writes
    assert "attribute_not_exists(step_id)" in writes[0][1]["ConditionExpression"] and "lease_until < :now" in writes[0][1]["ConditionExpression"]
    assert "claim_token = :tok" in writes[1][1]["ConditionExpression"] and "#st = :started" in writes[1][1]["ConditionExpression"]
    assert "runner = :me" not in writes[1][1]["ConditionExpression"], "the runner NAME is information; two containers can share it"


@test(False)
def test_an_ambiguous_failure_is_resolved_by_reading_the_claim_token():
    st, ledger = step(1, "a", "create_table", KEYS), "t_ledger"
    boom = DdbError("InternalServerError", "injected", {})
    # the claim landed, the response was lost, the retry met our own item: that is success, not `busy`
    fk = LedgerFake({"PutItem": [(True, boom)]})
    tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
    assert tok and fk.items["0001"]["claim_token"]["S"] == tok and [o for o, _ in fk.sent].count("PutItem") == 2, "retried once, then resolved by a consistent read"
    assert any(o == "GetItem" and p.get("ConsistentRead") is True for o, p in fk.sent), "the resolution read must be strongly consistent"
    # someone else holds it: the same conflict is still a refusal
    other = LedgerFake({"PutItem": [(False, boom)]})
    other.items["0001"] = {"step_id": {"S": "0001"}, "state": {"S": "STARTED"}, "claim_token": {"S": "someone-else"}, "lease_until": {"N": "99999"}}
    assert migrate._claim(ledger, st, "r1", ledger_env(other)) is None
    # the record landed, the response was lost, the retry got a failed condition: our record is there, success
    fk = LedgerFake()
    tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
    fk.faults["UpdateItem"] = [(True, boom)]
    migrate._finish(ledger, st, tok, ledger_env(fk))
    assert fk.items["0001"]["state"]["S"] == "APPLIED"
    # a record refused because another claim holds the step stays an error
    fk = LedgerFake({"UpdateItem": [(False, boom)]})
    migrate._claim(ledger, st, "r1", ledger_env(fk))
    fk.items["0001"]["claim_token"] = {"S": "someone-else"}
    assert "lost its claim" in str(raises(migrate.MigrationError, lambda: migrate._finish(ledger, st, "mine", ledger_env(fk))))


@test(False)
def test_the_action_bound_counts_every_poll_call_and_the_lease_outlasts_it():
    # a poll is one DescribeTable (its own retry budget plus the overshoot) and one sleep: the bound is derived from the SAME constants, not copied
    per_poll = migrate.GSI_WAIT_DELAY_S + retry.TOTAL_DEADLINE_S + retry.DEADLINE_OVERSHOOT_S
    assert migrate.POLL_CALL_BOUND_S == retry.TOTAL_DEADLINE_S + retry.DEADLINE_OVERSHOOT_S, migrate.POLL_CALL_BOUND_S
    assert abs(migrate.ACTION_BOUND_S - migrate.GSI_WAIT_ATTEMPTS * per_poll) < 1e-9, (migrate.ACTION_BOUND_S, migrate.GSI_WAIT_ATTEMPTS * per_poll)
    assert migrate.ACTION_BOUND_S > migrate.GSI_WAIT_ATTEMPTS * migrate.GSI_WAIT_DELAY_S, "the sleeps alone are not the bound"
    assert migrate.LEASE_S > migrate.ACTION_BOUND_S, "a renewed lease (a full LEASE_S) must outlast the longest action: %s vs %s" % (migrate.LEASE_S, migrate.ACTION_BOUND_S)
    # and the bound is what the wait does: the polls (GSI_WAIT_ATTEMPTS of them) each sleep GSI_WAIT_DELAY_S, each call limited by TOTAL_DEADLINE_S + overshoot
    never = Fake(lambda k: table_desc("CREATING") if k > 1 else table_desc(None))
    raises(migrate.MigrationError, lambda: migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "t", migrate.Env(send=never.send, sleep=never.slept.append)))
    assert len(never.slept) * (migrate.GSI_WAIT_DELAY_S + migrate.POLL_CALL_BOUND_S) <= migrate.ACTION_BOUND_S + 1e-9


def transport_faults_for(op, n=retry.MAX_ATTEMPTS, landed_first=False, exc=None):
    """n transport faults for `op`; the first one lands the request first when landed_first (a lost response)."""
    return {op: [(landed_first and i == 0, exc or ddb.socket.timeout("timed out")) for i in range(n)]}


@test(False)
def test_a_transport_error_on_a_ledger_write_is_resolved_by_reading_the_claim_token():
    st, ledger = step(1, "a", "create_table", KEYS), "t_ledger"
    for exc in (ddb.socket.timeout("timed out"), ddb.urllib.error.URLError(ConnectionRefusedError(111, "refused")), ConnectionResetError(104, "reset")):
        # CLAIM: the put landed, every answer was lost: the read shows our token, success (not busy, not a traceback)
        fk = LedgerFake(transport_faults_for("PutItem", landed_first=True, exc=exc))
        tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
        assert tok and fk.items["0001"]["claim_token"]["S"] == tok and [o for o, _ in fk.sent].count("PutItem") == retry.MAX_ATTEMPTS, type(exc)
        # CLAIM: it never landed and the record is absent: nothing proves it is someone else's, so it is the failure itself, never `busy`
        fk = LedgerFake(transport_faults_for("PutItem", exc=exc))
        e = raises(retry.BudgetExhausted, lambda: migrate._claim(ledger, st, "r1", ledger_env(fk)))
        assert e.ambiguous and e.__cause__ is exc and "0001" not in fk.items, type(exc)
        # CLAIM: it never landed and another runner holds the step: the same refusal as for a failed condition
        fk = LedgerFake(transport_faults_for("PutItem", exc=exc))
        fk.items["0001"] = {"step_id": {"S": "0001"}, "state": {"S": "STARTED"}, "claim_token": {"S": "someone-else"}, "lease_until": {"N": "99999"}}
        assert migrate._claim(ledger, st, "r1", ledger_env(fk)) is None
        # RECORD: the update landed, every answer was lost: success
        fk = LedgerFake()
        tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
        fk.faults.update(transport_faults_for("UpdateItem", landed_first=True, exc=exc))
        migrate._finish(ledger, st, tok, ledger_env(fk))
        assert fk.items["0001"]["state"]["S"] == "APPLIED", type(exc)
        # RECORD: it never landed and the step is still ours: the failure itself; someone else's claim: lost
        fk = LedgerFake()
        tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
        fk.faults.update(transport_faults_for("UpdateItem", exc=exc))
        raises(retry.BudgetExhausted, lambda: migrate._finish(ledger, st, tok, ledger_env(fk)))
        assert fk.items["0001"]["state"]["S"] == "STARTED"
        fk.faults.update(transport_faults_for("UpdateItem", exc=exc))
        fk.items["0001"]["claim_token"] = {"S": "someone-else"}
        assert "lost its claim" in str(raises(migrate.MigrationError, lambda: migrate._finish(ledger, st, tok, ledger_env(fk))))
        # RENEW: the extension landed, every answer was lost: the lease is a full term, success
        clk, fk = Clocked(1000), LedgerFake()
        env = migrate.Env(send=fk.send, sleep=fk.slept.append, clock=clk)
        tok = migrate._claim(ledger, st, "r1", env)
        clk.advance(10)
        fk.faults.update(transport_faults_for("UpdateItem", landed_first=True, exc=exc))
        migrate._renew(ledger, st, tok, env)
        assert lease_left(fk, clk) == migrate.LEASE_S
        # RELEASE never hides the error that led to it, even when its own write is lost
        fk = LedgerFake()
        tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
        fk.faults.update(transport_faults_for("UpdateItem", exc=exc))
        with contextlib.redirect_stderr(io.StringIO()):
            migrate._release(ledger, st, tok, ledger_env(fk))
    # an exception that is not a transport error surfaces untouched, on the first send
    odd = ValueError("not a transport error")
    fk = LedgerFake({"PutItem": [(False, odd)]})
    assert raises(ValueError, lambda: migrate._claim(ledger, st, "r1", ledger_env(fk))) is odd and [o for o, _ in fk.sent].count("PutItem") == 1


class ArmedFake(LedgerFake):
    """A ledger fake whose GetItem times out once `armed` (set by the action, i.e. after the action ran and before the step is recorded)."""
    armed = False

    def send(self, op, payload, endpoint=None, timeout=None):
        if self.armed and op == "GetItem":
            self.sent.append((op, payload))
            raise ddb.socket.timeout("timed out")
        return super().send(op, payload, endpoint, timeout)


@test(False)
def test_a_failed_record_releases_the_claim_so_the_next_runner_takes_over_at_once():
    st = step(1, "a", "create_table", KEYS)
    ran = []
    acts = {"create_table": lambda p, t, e: ran.append(1)}
    for label, build in (("the record still shows STARTED with our token", lambda: LedgerFake()), ("the read-back of the record times out", lambda: ArmedFake())):
        fk = build()
        env = ledger_env(fk)

        def action(p, t, e, fk=fk, label=label):
            ran.append(1)
            if label.startswith("the read-back"):
                fk.armed = True
                fk.faults["UpdateItem"] = [(False, DdbError("ConditionalCheckFailedException", "injected", {}))]
            else:
                fk.faults["UpdateItem"] = [(False, ddb.socket.timeout("timed out"))] * retry.MAX_ATTEMPTS
        ran.clear()
        e = raises(DdbError, lambda: migrate.run([st], "t", "r1", env=env, actions={"create_table": action}))
        assert isinstance(e, retry.BudgetExhausted) and "ran out of budget" in str(e), "%s: the ORIGINAL failure is raised: %r" % (label, e)
        assert fk.items["0001"]["lease_until"]["N"] == "0" and fk.items["0001"]["state"]["S"] == "STARTED", label + ": the claim was released"
        assert [p for o, p in fk.sent if o == "UpdateItem" and ":zero" in p["ExpressionAttributeValues"]], label
        fk.armed = False
        # a second runner, at the SAME clock (far inside the old lease), claims, re-runs the idempotent action and records: exactly one record
        out = migrate.run([st], "t", "r2", env=env, actions=acts)
        assert out == [("0001", "applied")] and fk.items["0001"]["state"]["S"] == "APPLIED" and len(fk.items) == 1, (label, out)


@test(False)
def test_a_release_that_fails_says_so_and_never_masks_the_error_that_led_to_it():
    st, ledger = step(1, "a", "create_table", KEYS), "t_ledger"
    fk = LedgerFake()
    tok = migrate._claim(ledger, st, "r1", ledger_env(fk))
    fk.faults["UpdateItem"] = [(False, ddb.socket.timeout("timed out"))] * retry.MAX_ATTEMPTS
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        assert migrate._release(ledger, st, tok, ledger_env(fk)) is None, "the caller's flow is unchanged: no raise, no value"
    lines = err.getvalue().splitlines()
    assert len(lines) == 1 and "step 0001" in lines[0] and "could not release" in lines[0] and "expires by its lease" in lines[0], lines
    # through run(): the finish AND the release both fail; the finish error is the one raised
    fk2 = LedgerFake()

    def action(p, t, e):
        fk2.faults["UpdateItem"] = [(False, ddb.socket.timeout("finish"))] * retry.MAX_ATTEMPTS + [(False, ddb.socket.timeout("release"))] * retry.MAX_ATTEMPTS
    err2 = io.StringIO()
    with contextlib.redirect_stderr(err2):
        e = raises(retry.BudgetExhausted, lambda: migrate.run([st], "t", "r1", env=ledger_env(fk2), actions={"create_table": action}))
    assert "finish" in str(e.last) and "could not release" in err2.getvalue(), (str(e.last), err2.getvalue())
    assert fk2.items["0001"]["state"]["S"] == "STARTED", "nothing was recorded"


@test(False)
def test_main_prints_one_line_and_exits_non_zero_for_a_refusal_a_budget_end_or_a_transport_error():
    real_run = migrate.run
    try:
        cases = (("a migration failure", migrate.MigrationError("boom"), "FAILED: boom"), ("a refusal", migrate.MigrationRefused("no"), "REFUSED: no"),
                 ("a budget end", retry.BudgetExhausted("PutItem", ddb.socket.timeout("timed out"), 5, 1.5, True), "ran out of budget after 5 attempt(s)"),
                 ("an un-retried service error", DdbError("ValidationException", "bad", {}), "ValidationException"),
                 ("a transport error", ddb.socket.timeout("timed out"), "timed out"), ("a refused connection", ddb.urllib.error.URLError(ConnectionRefusedError(111, "refused")), "refused"))
        for label, exc, want in cases:
            want_rc = 1 if isinstance(exc, migrate.MigrationRefused) else 3   # a refused migration and a self-error never share an exit code
            def boom(*a, **k):
                raise exc
            migrate.run = boom
            err, out = io.StringIO(), io.StringIO()
            with contextlib.redirect_stderr(err), contextlib.redirect_stdout(out):
                rc = migrate.main(["migrate.py"])
            lines = err.getvalue().splitlines()
            assert rc == want_rc and len(lines) == 1 and want in lines[0] and "Traceback" not in err.getvalue() and out.getvalue() == "", (label, rc, err.getvalue())
        # an unrelated exception is a bug, not a result: it still surfaces
        def odd(*a, **k):
            raise ValueError("a bug")
        migrate.run = odd
        raises(ValueError, lambda: migrate.main(["migrate.py"]))
    finally:
        migrate.run = real_run


@test(True)
def test_steps_apply_in_order_are_recorded_and_not_reapplied():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:2]
    assert migrate.run(steps, t, "r1", actions=acts) == [("0001", "applied"), ("0002", "applied")]
    assert seen == ["create_table", "create_gsi"] and has_index(t)
    assert ledger_state(t) == {"0001": "APPLIED", "0002": "APPLIED"}
    assert migrate.run(steps, t, "r2", actions=acts) == [("0001", "skipped"), ("0002", "skipped")]
    assert seen == ["create_table", "create_gsi"], "a recorded step is never applied again"


@test(True)
def test_second_runner_is_refused_while_the_first_holds_the_claim():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:2]
    b_result = []

    def b_runs(step_id):
        if step_id == "0001" and not b_result:
            b_result.append(migrate.run(steps, t, "runner-b", actions=acts))
    a = migrate.run(steps, t, "runner-a", actions=acts, on_claimed=b_runs)
    assert b_result == [[("0001", "busy")]], "B arrived between A's claim and A's record: B must not apply and must not skip ahead, got %s" % b_result
    assert a == [("0001", "applied"), ("0002", "applied")] and seen == ["create_table", "create_gsi"], (a, seen)
    assert migrate.run(steps, t, "runner-b", actions=acts) == [("0001", "skipped"), ("0002", "skipped")]


@test(True)
def test_two_runners_in_threads_apply_each_step_exactly_once():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:2]
    migrate.ensure_ledger(t, migrate.Env())   # both runners may create it; the race under test is the step claim
    gate, results = threading.Barrier(2), {}

    def runner(name):
        gate.wait()
        try:
            results[name] = migrate.run(steps, t, name, actions=acts)
        except Exception as e:  # reported by the assertion below, never swallowed
            results[name] = e
    ths = [threading.Thread(target=runner, args=(n_,)) for n_ in ("ra", "rb")]
    [x.start() for x in ths]
    [x.join(60) for x in ths]
    assert all(isinstance(v, list) for v in results.values()), results
    applied = [(sid, who) for who, r in results.items() for sid, o in r if o == "applied"]
    for sid in ("0001", "0002"):
        assert sum(1 for s_, _w in applied if s_ == sid) <= 1, "step %s applied by two runners: %s" % (sid, applied)
    assert seen.count("create_table") == 1 and seen.count("create_gsi") <= 1, seen
    # whatever the interleaving was, one more run finishes the plan and every step is recorded once
    migrate.run(steps, t, "rc", actions=acts)
    assert ledger_state(t) == {"0001": "APPLIED", "0002": "APPLIED"} and has_index(t)
    assert seen.count("create_table") == 1 and seen.count("create_gsi") == 1, seen


@test(True)
def test_expired_lease_is_taken_over_and_a_live_one_is_not():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [10_000]
    ea, eb = migrate.Env(clock=lambda: clock[0]), migrate.Env(clock=lambda: clock[0])
    ledger = migrate.ensure_ledger(t, ea)
    assert migrate._claim(ledger, steps[0], "ra", ea), "A claims and then dies without releasing (a killed process)"
    clock[0] += 10
    assert migrate.run(steps, t, "rb", env=eb, actions=acts) == [("0001", "busy")] and seen == [], "the lease is still live: not taken over"
    clock[0] += migrate.LEASE_S + 1
    assert migrate.run(steps, t, "rb", env=eb, actions=acts) == [("0001", "applied")], "the lease expired: B takes over"


@test(True)
def test_same_runner_id_cannot_record_over_another_claim():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [50_000]
    ea, eb = migrate.Env(clock=lambda: clock[0]), migrate.Env(clock=lambda: clock[0])
    ledger = migrate.ensure_ledger(t, ea)
    tok_a = migrate._claim(ledger, steps[0], "migrator", ea)
    clock[0] += migrate.LEASE_S + 1
    tok_b = migrate._claim(ledger, steps[0], "migrator", eb)     # every container is pid 1 and named alike
    assert tok_a and tok_b and tok_a != tok_b
    assert "lost its claim" in str(raises(migrate.MigrationError, lambda: migrate._finish(ledger, steps[0], tok_a, ea)))
    assert ledger_state(t) == {"0001": "STARTED"}, "B's claim is untouched by A's late record"
    migrate._finish(ledger, steps[0], tok_b, eb)
    assert ledger_state(t) == {"0001": "APPLIED"}
    # the same through run(): A stalls after its claim past the lease, B (same name) applies and records; A must report that it lost the claim
    t2 = new_table()

    def b_takes_over(step_id):
        clock[0] += migrate.LEASE_S + 1
        assert migrate.run(steps, t2, "migrator", env=eb, actions=acts) == [("0001", "applied")]
    e = raises(migrate.MigrationError, lambda: migrate.run(steps, t2, "migrator", env=ea, actions=acts, on_claimed=b_takes_over))
    assert "lost" in str(e), e
    assert ledger_state(t2) == {"0001": "APPLIED"}


@test(True)
def test_the_claim_is_rechecked_before_the_action_runs():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [70_000]
    ea, eb = migrate.Env(clock=lambda: clock[0]), migrate.Env(clock=lambda: clock[0])

    def b_takes_over(step_id):
        clock[0] += migrate.LEASE_S + 1
        migrate.run(steps, t, "rb", env=eb, actions=acts)
    e = raises(migrate.MigrationError, lambda: migrate.run(steps, t, "ra", env=ea, actions=acts, on_claimed=b_takes_over))
    assert "lost" in str(e) and seen == ["create_table"], "A must stop BEFORE its action: only B's action ran, got %s" % seen
    # an expired lease alone (nobody took over) is also not a claim to act on
    t2, seen2, acts2 = new_table(), *counting()
    clock2 = [90_000]
    ec = migrate.Env(clock=lambda: clock2[0])
    raises(migrate.MigrationError, lambda: migrate.run(steps, t2, "rc", env=ec, actions=acts2, on_claimed=lambda sid: clock2.__setitem__(0, clock2[0] + migrate.LEASE_S + 5)))
    assert seen2 == []


class Clocked:
    """A mutable clock for the lease tests."""
    def __init__(self, now):
        self.now = now

    def __call__(self):
        return self.now

    def advance(self, s_):
        self.now += s_


def lease_left(fk, clk):
    return int(fk.items["0001"]["lease_until"]["N"]) - clk.now


@test(False)
def test_a_lease_shorter_than_the_action_bound_is_renewed_before_the_action():
    st = step(1, "a", "create_table", KEYS)
    clk, fk, at_action = Clocked(1000), LedgerFake(), []
    env = migrate.Env(send=fk.send, sleep=fk.slept.append, clock=clk)
    ledger = "t_ledger"
    tok = migrate._claim(ledger, st, "r1", env)
    clk.now += migrate.LEASE_S - migrate.ACTION_BOUND_S + 5          # 55 s of lease left: less than the action may take (60 s)
    assert lease_left(fk, clk) < migrate.ACTION_BOUND_S
    migrate._still_mine(ledger, st, tok, env)
    assert lease_left(fk, clk) == migrate.LEASE_S, "the lease was extended to a full term before the action"
    renews = [p for o, p in fk.sent if o == "UpdateItem" and ":newlease" in p["ExpressionAttributeValues"]]
    assert len(renews) == 1 and "claim_token = :tok" in renews[0]["ConditionExpression"] and "#st = :started" in renews[0]["ConditionExpression"], renews
    # through run(): at the moment the action starts the lease outlasts the action's own bound
    fk2, clk2 = LedgerFake(), Clocked(5000)
    env2 = migrate.Env(send=fk2.send, sleep=fk2.slept.append, clock=clk2)
    out = migrate.run([st], "t", "r1", env=env2, actions={"create_table": lambda p, t_, e: at_action.append(lease_left(fk2, clk2))},
                      on_claimed=lambda sid: clk2.advance(migrate.LEASE_S - migrate.ACTION_BOUND_S + 5))
    assert out == [("0001", "applied")] and at_action and at_action[0] > migrate.ACTION_BOUND_S, at_action
    # a lease with room to spare is left alone: no renewal write
    fk3, clk3 = LedgerFake(), Clocked(9000)
    env3 = migrate.Env(send=fk3.send, sleep=fk3.slept.append, clock=clk3)
    tok3 = migrate._claim(ledger, st, "r1", env3)
    clk3.now += 10
    migrate._still_mine(ledger, st, tok3, env3)
    assert not [1 for o, p in fk3.sent if o == "UpdateItem"], "enough lease left: nothing to renew"


@test(False)
def test_a_renewal_with_a_stale_token_is_refused_and_the_action_does_not_run():
    st, ledger = step(1, "a", "create_table", KEYS), "t_ledger"
    clk, fk = Clocked(1000), LedgerFake()
    env = migrate.Env(send=fk.send, sleep=fk.slept.append, clock=clk)
    migrate._claim(ledger, st, "r1", env)
    before = dict(fk.items["0001"]["lease_until"])
    e = raises(migrate.MigrationError, lambda: migrate._renew(ledger, st, "stale-token", env))
    assert "lost its claim" in str(e) and fk.items["0001"]["lease_until"] == before, "the lease of the real holder is untouched"
    # the claim changes hands between the check read and the renewal: refused, and the action never starts
    seen = []

    class Steals(LedgerFake):
        def apply(self, op, payload):
            if op == "UpdateItem" and ":newlease" in payload["ExpressionAttributeValues"]:
                self.items["0001"]["claim_token"] = {"S": "someone-else"}
            return super().apply(op, payload)
    fk2, clk2 = Steals(), Clocked(5000)
    env2 = migrate.Env(send=fk2.send, sleep=fk2.slept.append, clock=clk2)
    e = raises(migrate.MigrationError, lambda: migrate.run([st], "t", "r1", env=env2, actions={"create_table": lambda p, t_, x: seen.append(1)},
                                                            on_claimed=lambda sid: clk2.advance(migrate.LEASE_S - 5)))
    assert "lost its claim" in str(e) and seen == [], (str(e), seen)
    assert fk2.items["0001"]["claim_token"]["S"] == "someone-else", "nothing overwrote the new holder's claim"


@test(True)
def test_renewal_on_the_emulator_extends_only_our_own_live_claim():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [200_000]
    env = migrate.Env(clock=lambda: clock[0])
    ledger = migrate.ensure_ledger(t, env)
    st = steps[0]
    tok = migrate._claim(ledger, st, "ra", env)
    clock[0] += migrate.LEASE_S - 5
    migrate._renew(ledger, st, tok, env)
    assert int(migrate._record(ledger, st["step"], env)["lease_until"]["N"]) == clock[0] + migrate.LEASE_S
    assert "lost its claim" in str(raises(migrate.MigrationError, lambda: migrate._renew(ledger, st, "stale-token", env)))
    clock[0] += migrate.LEASE_S + 1          # our lease is over: even our own token may not revive it
    assert "lost its claim" in str(raises(migrate.MigrationError, lambda: migrate._renew(ledger, st, tok, env)))
    # a run whose claim is short of lease at the check renews it and applies exactly once
    t2, seen2, acts2 = new_table(), *counting()
    clock2 = [300_000]
    env2 = migrate.Env(clock=lambda: clock2[0])
    ledger2, at_action = t2 + migrate.LEDGER_SUFFIX, []
    watch = {"create_table": lambda p, t_, e: (at_action.append(int(migrate._record(ledger2, "0001", e)["lease_until"]["N"]) - clock2[0]), acts2["create_table"](p, t_, e))}
    out = migrate.run(steps, t2, "rb", env=env2, actions=watch, on_claimed=lambda sid: clock2.__setitem__(0, clock2[0] + migrate.LEASE_S - 5))
    assert out == [("0001", "applied")] and seen2 == ["create_table"], (out, seen2)
    assert at_action and at_action[0] > migrate.ACTION_BOUND_S, "the lease left when the action starts outlasts its bound: %s" % at_action


@test(True)
def test_a_failed_action_releases_the_claim_at_once():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [10_000]
    env = migrate.Env(clock=lambda: clock[0])
    crashed = dict(acts, create_table=lambda p, tb, e: (_ for _ in ()).throw(RuntimeError("the action failed")))
    raises(RuntimeError, lambda: migrate.run(steps, t, "ra", env=env, actions=crashed))
    assert migrate.run(steps, t, "rb", env=env, actions=acts) == [("0001", "applied")], "no 300 s wait: the failed claim was released"


@test(True)
def test_ledger_rows_without_a_step_file_are_refused():
    t, seen, acts = new_table(), *counting()
    migrate.run(plan()[:2], t, "r1", actions=acts)
    e = raises(migrate.MigrationRefused, lambda: migrate.run(plan()[:1], t, "r1", actions=acts))
    assert "0002" in str(e) and "no step file" in str(e), e
    raises(migrate.MigrationRefused, lambda: migrate.run([], t, "r1", actions=acts))


@test(True)
def test_an_edited_schema_file_refuses_the_applied_step():
    t = new_table()
    with tempfile.TemporaryDirectory() as d:
        sp = os.path.join(d, "orders.table.json")
        with open(sp, "w") as f:
            json.dump({"table_name": t, "note": "v1"}, f)
        old, migrate.SCHEMA_PATH = migrate.SCHEMA_PATH, sp
        try:
            noop = {"apply_schema": lambda p, tb, e: None}
            steps = [step(1, "baseline", "apply_schema", {})]
            assert migrate.run(steps, t, "r1", actions=noop) == [("0001", "applied")]
            assert migrate.run(steps, t, "r1", actions=noop) == [("0001", "skipped")]
            with open(sp, "w") as f:
                json.dump({"table_name": t, "note": "v2"}, f)
            e = raises(migrate.MigrationRefused, lambda: migrate.run(steps, t, "r1", actions=noop))
            assert "0001" in str(e) and "orders.table.json" in str(e), "the refusal names the step and the file: %s" % e
        finally:
            migrate.SCHEMA_PATH = old


@test(True)
def test_apply_schema_failure_is_a_normal_error_not_a_system_exit():
    t = new_table()
    call("CreateTable", {"TableName": t, "KeySchema": KEYS["key_schema"], "AttributeDefinitions": KEYS["attribute_definitions"], "BillingMode": "PAY_PER_REQUEST"})
    with tempfile.TemporaryDirectory() as d:
        schema = json.load(open(migrate.SCHEMA_PATH))
        schema["table_name"] = t     # the table exists with ONE key attribute; the schema wants two: apply_tables refuses with SystemExit
        sp = os.path.join(d, "orders.table.json")
        json.dump(schema, open(sp, "w"))
        old, migrate.SCHEMA_PATH = migrate.SCHEMA_PATH, sp
        try:
            e = raises(migrate.MigrationError, lambda: migrate.run([step(1, "baseline", "apply_schema", {})], t, "r1"))
            assert "REFUSED" in str(e), e
        finally:
            migrate.SCHEMA_PATH = old


@test(True)
def test_destructive_step_refuses_without_the_flag_and_before_anything_runs():
    t, seen, acts = new_table(), *counting()
    e = raises(migrate.MigrationRefused, lambda: migrate.run(plan(), t, "r1", actions=acts))
    assert "destructive" in str(e) and seen == [], "the refusal comes before step 0001 is claimed or applied: %s" % seen
    assert not ledger_state(t), "no ledger item was written"
    migrate.run(plan()[:2], t, "r1", actions=acts)
    assert has_index(t)
    raises(migrate.MigrationRefused, lambda: migrate.run(plan(), t, "r1", actions=acts))
    assert has_index(t) and "0003" not in ledger_state(t), "the index is still there and the step is not recorded"
    assert migrate.run(plan(), t, "r1", allow_destructive=True, actions=acts)[-1] == ("0003", "applied")
    assert not has_index(t) and ledger_state(t)["0003"] == "APPLIED"


@test(True)
def test_an_edited_history_is_refused():
    t = new_table()
    migrate.run(plan()[:1], t, "r1")
    edited = plan()[:1]
    edited[0]["params"] = dict(KEYS, billing_mode="PROVISIONED")
    e = raises(migrate.MigrationRefused, lambda: migrate.run(edited, t, "r1"))
    assert "adding a step" in str(e)


# ---- the audit of the migration machinery (FAIL-OPEN CLASSES): every input below was ACCEPTED, forwarded or crashed before its rule existed -------------------------------------

def _files(files):
    """Writes {name: bytes | str | dict} into a fresh directory and loads it with the runner's own loader; returns (steps or the exception)."""
    with tempfile.TemporaryDirectory() as d:
        for fname, doc in files.items():
            raw = doc if isinstance(doc, bytes) else (doc if isinstance(doc, str) else json.dumps(doc)).encode("utf-8")
            with open(os.path.join(d, fname), "wb") as f:
                f.write(raw)
        return migrate.load_steps(d)


def _refused(files, want):
    e = raises(migrate.MigrationError, lambda: _files(files))
    assert want in str(e), (want, str(e))
    return e


GOOD = step(1, "a", "create_table", dict(KEYS))


@test(False)
def test_the_loader_refuses_every_unprovable_file_and_entry():
    ok = json.dumps(GOOD)
    dup = '{"step":"0001","name":"a","action":"apply_schema","action":"create_table","destructive":false,"params":{}}'
    cases = (("a duplicate key", {"0001_a.json": dup}, "duplicate key"),
             ("NaN", {"0001_a.json": ok.replace('"S"', "NaN", 1)}, "NaN"),
             ("Infinity", {"0001_a.json": ok.replace('"S"', "Infinity", 1)}, "Infinity"),
             ("a float", {"0001_a.json": ok.replace('"S"', "1.5", 1)}, "non-integer"),
             ("an integer of 40 digits", {"0001_a.json": ok.replace('"S"', "9" * 40, 1)}, "digits"),
             ("a BOM", {"0001_a.json": b"\xef\xbb\xbf" + ok.encode()}, "strict JSON"),
             ("UTF-16", {"0001_a.json": ok.encode("utf-16")}, "strict JSON"),
             ("invalid UTF-8", {"0001_a.json": b"\xff\xfe\xfa" + ok.encode()}, "strict JSON"),
             ("nesting 65000 deep", {"0001_a.json": b"[" * 65000}, ""),
             ("a file past the size cap", {"0001_a.json": b" " * (migrate.MAX_STEP_BYTES + 1) + ok.encode()}, "larger than"),
             ("a top-level array", {"0001_a.json": "[]"}, "one JSON object"),
             ("a name that is not the file's", {"0001_a.json": step(1, "zzz", "create_table", dict(KEYS))}, "`name` must equal"),
             ("a stray .sql", {"0001_a.json": ok, "0002_b.sql": "x"}, "nothing is skipped"),
             ("a stray .JSON", {"0001_a.json": ok, "0002_b.JSON": ok}, "nothing is skipped"),
             ("a stray .json.bak", {"0001_a.json": ok, "0001_a.json.bak": ok}, "nothing is skipped"),
             ("a hidden file", {"0001_a.json": ok, ".hidden": "x"}, "nothing is skipped"),
             ("a duplicate number", {"0001_a.json": ok, "0001_b.json": json.dumps(step(1, "b", "create_table", dict(KEYS)))}, "no gap"),
             ("a directory with no entry", {}, "no step file"))
    for label, files, want in cases:
        try:
            _refused(files, want)
        except AssertionError as e:
            raise AssertionError("%s: %s" % (label, e)) from None
    with tempfile.TemporaryDirectory() as d:
        os.mkdir(os.path.join(d, "0001_a.json"))                                                    # a DIRECTORY named like a step
        assert "regular file" in str(raises(migrate.MigrationError, lambda: migrate.load_steps(d)))
    with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as e_:
        open(os.path.join(e_, "real.json"), "w").write(ok)
        os.symlink(os.path.join(e_, "real.json"), os.path.join(d, "0001_a.json"))                    # a SYMLINK named like a step
        assert "regular file" in str(raises(migrate.MigrationError, lambda: migrate.load_steps(d)))
    assert "cannot be listed" in str(raises(migrate.MigrationError, lambda: migrate.load_steps("/nonexistent-migrations-dir")))   # not a FileNotFoundError traceback
    assert len(_files({"0001_a.json": ok})) == 1


@test(False)
def test_the_params_of_every_action_are_a_closed_world():
    g = dict(GSI)
    bad = (("an unknown key", step(1, "a", "create_table", dict(KEYS, Evil=1)), "keys must be exactly"),
           ("a missing key", step(1, "a", "create_gsi", {}), "keys must be exactly"),
           ("apply_schema with a param", step(1, "a", "apply_schema", {"x": 1}), "keys must be exactly"),
           ("PROVISIONED billing", step(1, "a", "create_table", dict(KEYS, billing_mode="PROVISIONED")), "PAY_PER_REQUEST"),
           ("a string where a number belongs (capacity)", step(1, "a", "create_gsi", {"gsi": dict(g, ProvisionedThroughput={"ReadCapacityUnits": "5", "WriteCapacityUnits": 1}), "attribute_definitions": GSI_ATTRS}), "keys must be exactly"),
           ("an unbounded capacity", step(1, "a", "create_gsi", {"gsi": dict(g, ProvisionedThroughput={"ReadCapacityUnits": 10 ** 12, "WriteCapacityUnits": 10 ** 12}), "attribute_definitions": GSI_ATTRS}), "keys must be exactly"),
           ("an ALL projection", step(1, "a", "create_gsi", {"gsi": dict(g, Projection={"ProjectionType": "ALL"}), "attribute_definitions": GSI_ATTRS}), "KEYS_ONLY or INCLUDE"),
           ("INCLUDE without attributes", step(1, "a", "create_gsi", {"gsi": dict(g, Projection={"ProjectionType": "INCLUDE"}), "attribute_definitions": GSI_ATTRS}), "NonKeyAttributes"),
           ("an ARN as an index name", step(1, "a", "create_gsi", {"gsi": dict(g, IndexName="arn:aws:dynamodb:us-east-1:111122223333:table/x/index/y"), "attribute_definitions": GSI_ATTRS}), "not a valid name"),
           ("an ARN as the index to delete", step(1, "a", "delete_gsi", {"index_name": "arn:aws:dynamodb:us-east-1:111122223333:table/x"}, destructive=True), "not a valid name"),
           ("an attribute name past 255", step(1, "a", "create_table", {"key_schema": [{"AttributeName": "P" * 256, "KeyType": "HASH"}], "attribute_definitions": [{"AttributeName": "P" * 256, "AttributeType": "S"}]}), "not a valid name"),
           ("a key type that is not HASH", step(1, "a", "create_table", {"key_schema": [{"AttributeName": "PK", "KeyType": "RANGE"}], "attribute_definitions": KEYS["attribute_definitions"]}), "must be HASH"),
           ("an attribute type outside S/N/B", step(1, "a", "create_table", {"key_schema": KEYS["key_schema"], "attribute_definitions": [{"AttributeName": "PK", "AttributeType": "L"}]}), "AttributeType"),
           ("an unused attribute definition", step(1, "a", "create_table", {"key_schema": KEYS["key_schema"], "attribute_definitions": GSI_ATTRS}), "exactly the key attributes"),
           ("a gsi key attribute that is not defined", step(1, "a", "create_gsi", {"gsi": g, "attribute_definitions": KEYS["attribute_definitions"]}), "every attribute of the index key"),
           ("an extra key inside an attribute definition", step(1, "a", "create_table", {"key_schema": KEYS["key_schema"], "attribute_definitions": [{"AttributeName": "PK", "AttributeType": "S", "X": 1}]}), "keys must be exactly"))
    for label, st, want in bad:
        try:
            _refused({"0001_a.json": st}, want)
        except AssertionError as e:
            raise AssertionError("%s: %s" % (label, e)) from None
    for st in (step(1, "a", "create_table", dict(KEYS)), step(1, "a", "create_gsi", {"gsi": GSI, "attribute_definitions": GSI_ATTRS}),
               step(1, "a", "create_gsi", {"gsi": dict(GSI, Projection={"ProjectionType": "INCLUDE", "NonKeyAttributes": ["status"]}), "attribute_definitions": GSI_ATTRS}),
               step(1, "a", "delete_gsi", {"index_name": "gsi_a"}, destructive=True), step(1, "a", "apply_schema", {})):
        assert len(_files({"0001_a.json": st})) == 1, st["action"]
    # run() validates a step handed to it directly as strictly as the loader: nothing is sent
    fk = Fake(lambda n: table_desc(None))
    raises(migrate.MigrationRefused, lambda: migrate.run([step(1, "a", "create_gsi", {"gsi": dict(GSI, Projection={"ProjectionType": "ALL"}), "attribute_definitions": GSI_ATTRS})], "tbl_x", "r", env=migrate.Env(send=fk.send)))
    assert not [o for o, _ in fk.sent if o in ("UpdateTable", "PutItem")], fk.sent


@test(False)
def test_the_target_is_a_table_name_never_an_arn_and_the_endpoint_never_leaves_the_emulator():
    arn = "arn:aws:dynamodb:us-east-1:111122223333:table/victim"
    for bad in (arn, "a/b", "a b", "x" * 249, "tbl\n", "", "t:u"):
        fk = Fake(lambda n: table_desc(None))
        raises(migrate.MigrationRefused, lambda: migrate.run([GOOD], bad, "r", env=migrate.Env(send=fk.send)))
        assert fk.sent == [], (bad, fk.sent)                        # refused BEFORE a request
    for argv, want in ((["--table", arn], "not a table name"), (["--endpoint", "https://169.254.169.254"], "local emulator only"),
                       (["--endpoint", "http://169.254.169.254:80"], "local emulator only"), (["--endpoint", "file://localhost/etc/hosts"], "local emulator only"),
                       (["--endpoint", "http://user:pw@127.0.0.1:8000"], "no credentials"), (["--endpoint", "ftp://localhost/"], "scheme")):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = migrate.main(["migrate.py"] + argv)
        assert rc == 1 and want in err.getvalue() and err.getvalue().startswith("REFUSED"), (argv, rc, err.getvalue())
    for url in ("file://localhost/etc/hosts", "ftp://localhost/x", "http://127.0.0.1@evil.example/", "http://u:p@127.0.0.1/", "gopher://127.0.0.1/", "http://127.0.0.1:99999999/"):
        seen, out = _go(lambda r: (200, b"{}", {}), endpoint=url)
        assert isinstance(out, SystemExit) and seen == [], (url, out, seen)       # refused before the handler (so before any socket) saw a request


@test(False)
def test_apply_schema_acts_only_on_the_schemas_own_table():
    fk = Fake(lambda n: table_desc(None))
    schema = json.load(open(migrate.SCHEMA_PATH))
    e = raises(migrate.MigrationRefused, lambda: migrate.act_apply_schema({}, "some_other_table", migrate.Env(send=fk.send)))
    assert schema["table_name"] in str(e) and fk.sent == [], (str(e), fk.sent)


class Shaped:
    """A fake whose DescribeTable answers a given description for any table; every other call is recorded."""
    def __init__(self, desc):
        self.desc, self.sent = desc, []

    def send(self, op, payload, endpoint=None, timeout=None):
        self.sent.append((op, payload))
        return {"Table": self.desc} if op == "DescribeTable" else {}


@test(False)
def test_an_existing_table_index_or_ledger_of_another_shape_is_not_a_converge():
    env = lambda fk: migrate.Env(send=fk.send, sleep=lambda s_: None)
    other = [{"AttributeName": "OTHER", "KeyType": "HASH"}]
    fk = Shaped({"TableStatus": "ACTIVE", "KeySchema": other})
    e = raises(migrate.MigrationError, lambda: migrate.act_create_table(dict(KEYS), "tbl_x", env(fk)))
    assert "another key schema" in str(e), e
    live = {"TableStatus": "ACTIVE", "KeySchema": KEYS["key_schema"], "GlobalSecondaryIndexes": [{"IndexName": "gsi_a", "IndexStatus": "ACTIVE", "KeySchema": other, "Projection": {"ProjectionType": "KEYS_ONLY"}}]}
    fk = Shaped(live)
    e = raises(migrate.MigrationError, lambda: migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "tbl_x", env(fk)))
    assert "another definition" in str(e) and not [o for o, _ in fk.sent if o == "UpdateTable"], (e, fk.sent)
    live["GlobalSecondaryIndexes"][0].update(KeySchema=GSI["KeySchema"], Projection={"ProjectionType": "INCLUDE", "NonKeyAttributes": ["x"]})
    raises(migrate.MigrationError, lambda: migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "tbl_x", env(Shaped(live))))   # another projection
    live["GlobalSecondaryIndexes"][0]["Projection"] = {"ProjectionType": "KEYS_ONLY"}
    migrate.act_create_gsi({"gsi": GSI, "attribute_definitions": GSI_ATTRS}, "tbl_x", env(Shaped(live)))                                            # the SAME index converges
    raises(migrate.MigrationRefused, lambda: migrate.ensure_ledger("tbl_x", env(Shaped({"TableStatus": "ACTIVE", "KeySchema": other}))))          # a table of another shape named like the ledger
    import apply_tables
    schema = apply_tables.load(migrate.SCHEMA_PATH)
    g0 = schema["global_secondary_indexes"][0]
    cur = {"TableStatus": "ACTIVE", "KeySchema": schema["key_schema"], "DeletionProtectionEnabled": True,
           "GlobalSecondaryIndexes": [{"IndexName": g0["IndexName"], "IndexStatus": "ACTIVE", "KeySchema": other, "Projection": g0["Projection"]}]}
    calls = []

    def fake_call(op, payload, endpoint=None, timeout=20):
        calls.append(op)
        if op == "DescribeTable":
            return {"Table": cur}
        if op == "DescribeContinuousBackups":   # a READ (the protections of the live table, looked at before any write)
            return {"ContinuousBackupsDescription": {"PointInTimeRecoveryDescription": {"PointInTimeRecoveryStatus": "ENABLED"}}}
        raise AssertionError("an index of another shape must be refused before any write: %s" % op)
    real = apply_tables.call
    try:
        apply_tables.call = fake_call
        e = raises(SystemExit, lambda: apply_tables.apply(schema, None))
    finally:
        apply_tables.call = real
    assert "REFUSED" in str(e) and "another definition" in str(e), e
    for key, val in (("deletion_protection", False), ("point_in_time_recovery", False), ("billing_mode", "PROVISIONED"), ("table_name", "arn:aws:dynamodb:us-east-1:111122223333:table/x")):
        bad = dict(schema, **{key: val})
        assert "REFUSED" in str(raises(SystemExit, lambda: apply_tables.validate_schema(bad))), key
    raises(SystemExit, lambda: apply_tables.validate_schema(dict(schema, ttl={"enabled": False, "attribute": "expires_at"})))
    raises(SystemExit, lambda: apply_tables.validate_schema(dict(schema, global_secondary_indexes=[dict(g0, Projection={"ProjectionType": "ALL"})])))
    apply_tables.validate_schema(schema)


class LedgerRows:
    """A fake with ledger rows planted by hand: GetItem answers them, everything else is recorded."""
    def __init__(self, rows):
        self.rows, self.sent = rows, []

    def send(self, op, payload, endpoint=None, timeout=None):
        self.sent.append((op, payload))
        if op == "DescribeTable":
            return {"Table": {"TableStatus": "ACTIVE", "KeySchema": [{"AttributeName": "step_id", "KeyType": "HASH"}]}}
        if op == "GetItem":
            return {"Item": self.rows[payload["Key"]["step_id"]["S"]]} if payload["Key"]["step_id"]["S"] in self.rows else {}
        return {}


@test(False)
def test_a_ledger_row_the_runner_did_not_write_is_refused_by_name_not_a_traceback_or_a_silent_busy():
    full = {"step_id": {"S": "0001"}, "checksum": {"S": "x"}, "claim_token": {"S": "t"}, "lease_until": {"N": "1"}}
    for label, row in (("a garbage state", dict(full, state={"S": "WEIRD"})), ("no state", dict(full)), ("a state of the wrong type", dict(full, state={"N": "1"})),
                       ("no checksum", {k: v for k, v in dict(full, state={"S": "APPLIED"}).items() if k != "checksum"}), ("no claim token", {k: v for k, v in dict(full, state={"S": "STARTED"}).items() if k != "claim_token"})):
        fk = LedgerRows({"0001": row})
        e = raises(migrate.MigrationRefused, lambda: migrate.run([GOOD], "tbl_x", "r", env=migrate.Env(send=fk.send, sleep=lambda s_: None)))
        assert "not one this runner wrote" in str(e), (label, e)
        assert not [o for o, _ in fk.sent if o in ("PutItem", "UpdateItem", "CreateTable")], (label, fk.sent)
    fk = LedgerRows({"0002": dict(full, state={"S": "WEIRD"})})                                       # the row just past the last step file
    e = raises(migrate.MigrationRefused, lambda: migrate.run([GOOD], "tbl_x", "r", env=migrate.Env(send=fk.send, sleep=lambda s_: None)))
    assert "not one this runner wrote" in str(e), e


class _Handler:
    """Builds a urllib handler over scripted answers: it sits after the ProxyHandler (order 101) and before the real HTTPHandler (500), so no socket is ever opened."""
    @staticmethod
    def make(answer, seen):
        class H(ddb.urllib.request.BaseHandler):
            handler_order = 101

            def http_open(self, req):
                seen.append((req.host, req.full_url))
                code, body, headers = answer(req)
                m = email.message.Message()
                for k, v in headers.items():
                    m[k] = v
                r = ddb.urllib.response.addinfourl(body if hasattr(body, "read") else io.BytesIO(body), m, req.full_url, code)
                r.msg = "scripted"
                return r
        return H()


def _go(answer, endpoint="http://127.0.0.1:8000", timeout=5, send=None):
    """ONE call through the scripted handler: returns (the requests that reached it, the response or the exception). `send(handlers)` makes the call when the operation under test is not DescribeTable."""
    seen = []
    handlers = [_Handler.make(answer, seen)]
    try:
        return seen, (send(handlers) if send else ddb.call("DescribeTable", {"TableName": "t"}, endpoint, timeout=timeout, _handlers=handlers))
    except BaseException as e:
        return seen, e


@test(False)
def test_the_client_never_follows_a_redirect_never_honours_a_proxy_and_never_trusts_a_body():
    # a redirect (to the metadata service) is NOT followed: the second request is never made
    seen, out = _go(lambda r: (302, b"", {"Location": "http://169.254.169.254/latest/meta-data/"}) if r.full_url.endswith(":8000") else (200, b'{"Table":{}}', {}))
    assert isinstance(out, DdbError) and out.code == "RedirectRefused" and len(seen) == 1, (out, seen)
    # an http_proxy in the environment does not reroute the request
    old = os.environ.get("http_proxy")
    os.environ["http_proxy"] = "http://127.0.0.1:3128"
    try:
        seen, out = _go(lambda r: (200, b"{}", {}))
    finally:
        os.environ.pop("http_proxy") if old is None else os.environ.__setitem__("http_proxy", old)
    assert out == {} and seen == [("127.0.0.1:8000", "http://127.0.0.1:8000")], (out, seen)
    # a 200 that is not JSON / not an object / not UTF-8 is a named error, never a ValueError
    for label, body in (("html", b"<html>"), ("a list", b"[]"), ("a number", b"1"), ("invalid UTF-8", b"\xff\xfe"), ("empty", b"")):
        _, out = _go(lambda r, b=body: (200, b, {}))
        assert isinstance(out, DdbError) and out.code == "MalformedResponse", (label, out)
    # an error status with a body that is not JSON is the same named error
    _, out = _go(lambda r: (503, b"<html>bad gateway</html>", {}))
    assert isinstance(out, DdbError) and out.code in ("MalformedResponse", "Unknown", "HTTPError"), out
    # a body past the cap is refused, not buffered
    _, out = _go(lambda r: (200, io.BytesIO(b"{" + b" " * (ddb.MAX_RESPONSE_BYTES + 10)), {}))
    assert isinstance(out, DdbError) and out.code == "ResponseTooLarge", out
    # a server that drips one byte at a time ends at the call's own deadline, not when the body ends
    class Drip(io.RawIOBase):
        def readable(self):
            return True

        def __init__(self):
            self.left = 200   # 200 x 20 ms = 4 s if nothing ends it: far past the 0.2 s deadline below

        def read(self, n=-1):
            time.sleep(0.02)
            self.left -= 1
            return b" " if self.left > 0 else b""

        read1 = read
    t0 = time.monotonic()
    _, out = _go(lambda r: (200, Drip(), {}), timeout=0.2)
    assert isinstance(out, TimeoutError) and time.monotonic() - t0 < 1.0, (out, time.monotonic() - t0)   # the deadline plus a margin; the body alone would take 4 s


@test(False)
def test_apply_schema_refuses_to_lower_a_protection_of_the_live_table_whatever_the_file_says():
    import apply_tables
    schema = apply_tables.load(migrate.SCHEMA_PATH)
    base = {"TableStatus": "ACTIVE", "KeySchema": schema["key_schema"], "DeletionProtectionEnabled": True, "BillingModeSummary": {"BillingMode": "PAY_PER_REQUEST"},
            "GlobalSecondaryIndexes": [{"IndexName": g["IndexName"], "IndexStatus": "ACTIVE"} for g in schema["global_secondary_indexes"]]}
    cases = (("deletion protection", dict(schema, deletion_protection=False), {}, "ENABLED", "deletion protection"),
             ("point-in-time recovery", dict(schema, point_in_time_recovery=False), {}, "ENABLED", "point-in-time recovery"),
             ("SSE", dict(schema, sse_enabled=False), {"SSEDescription": {"Status": "ENABLED"}}, "ENABLED", "server-side encryption"),
             ("billing mode (on-demand to provisioned)", dict(schema, billing_mode="PROVISIONED"), {}, "ENABLED", "billing mode"),
             ("billing mode (provisioned to on-demand)", schema, {"BillingModeSummary": {"BillingMode": "PROVISIONED"}}, "ENABLED", "billing mode"))
    real_call, real_validate = apply_tables.call, apply_tables.validate_schema
    try:
        apply_tables.validate_schema = lambda sc: None            # the file rule is NOT the protection under test: the runner compares the LIVE table
        for label, sch, live_extra, pitr, want in cases:
            sent = []

            def fake_call(op, payload, endpoint=None, timeout=20):
                sent.append(op)
                if op == "DescribeTable":
                    return {"Table": dict(base, **live_extra)}
                if op == "DescribeContinuousBackups":
                    return {"ContinuousBackupsDescription": {"PointInTimeRecoveryDescription": {"PointInTimeRecoveryStatus": pitr}}}
                raise AssertionError("%s: a lowering must be refused before any write, saw %s" % (label, op))
            apply_tables.call = fake_call
            e = raises(SystemExit, lambda: apply_tables.apply(sch, None))
            assert "REFUSED" in str(e) and want in str(e), (label, str(e))
    finally:
        apply_tables.call, apply_tables.validate_schema = real_call, real_validate
    assert apply_tables.lowerings(schema, base, "ENABLED") == []                                    # the shipped schema on a protected live table lowers nothing
    assert apply_tables.lowerings(schema, dict(base, DeletionProtectionEnabled=False), "DISABLED") == []   # raising a protection is not a lowering


def _drip_server(mode):
    """A loopback server that answers ONE request one byte per 50 ms, for ~5 s (far past the deadline the test sets): `body` after a complete header block, `headers` inside the header block, `status` inside the status line. Returns (port, connections, close)."""
    srv = ddb.socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)
    conns = []

    def serve(c):
        try:
            c.settimeout(3)
            c.recv(65536)
            if mode != "status":   # `status`: not even a complete status line, one byte at a time
                c.sendall(b"HTTP/1.1 200 OK\r\n" + (b"Content-Length: 100000\r\n\r\n" if mode == "body" else b""))
            for _ in range(100):
                c.sendall(b" " if mode == "body" else b"a")
                time.sleep(0.05)
        except OSError:
            pass
        finally:
            c.close()

    def accept():
        while True:
            try:
                c, _ = srv.accept()
            except OSError:
                return
            conns.append(1)
            threading.Thread(target=serve, args=(c,), daemon=True).start()
    threading.Thread(target=accept, daemon=True).start()
    return srv.getsockname()[1], conns, srv.close


@test(False)
def test_a_server_that_drips_the_body_or_the_headers_ends_at_the_deadline_and_a_write_is_never_resent():
    DEADLINE, MARGIN = 0.25, 0.6   # the drip is one byte per 50 ms (under the deadline, so only a TOTAL deadline can end the call), and the full answer would take ~5 s
    for mode in ("body", "headers", "status"):
        port, conns, close = _drip_server(mode)
        try:
            t0 = time.monotonic()
            try:
                ddb.call("DescribeTable", {"TableName": "t"}, "http://127.0.0.1:%d" % port, timeout=DEADLINE)
                raise AssertionError("%s: a dripped answer cannot complete" % mode)
            except (TimeoutError, DdbError) as e:
                got = e
            took = time.monotonic() - t0
            assert isinstance(got, TimeoutError) and took < DEADLINE + MARGIN, (mode, got, took)   # the deadline + a small margin, not "until the body ends" (that is ~5 s)
            # a WRITE whose outcome is unknown is raised after ONE send: the connection count is the proof
            before = len(conns)
            t0 = time.monotonic()
            raises(TimeoutError, lambda: retry.call_with_retry("PutItem", {"TableName": "t", "Item": {}}, endpoint="http://127.0.0.1:%d" % port, deadline_s=DEADLINE))
            assert len(conns) - before == 1 and time.monotonic() - t0 < DEADLINE + MARGIN, (mode, len(conns) - before)
        finally:
            close()


@test(False)
def test_an_operation_outside_the_closed_world_is_refused_before_anything_is_sent():
    ep = "http://127.0.0.1:8000"
    refused = {"DeleteTable": lambda h: ddb.call("DeleteTable", {"TableName": "t"}, ep, _handlers=h),
               "RestoreTableFromBackup": lambda h: ddb.call("RestoreTableFromBackup", {"TargetTableName": "t"}, ep, _handlers=h),
               "CreateBackup": lambda h: ddb.call("CreateBackup", {"TableName": "t"}, ep, _handlers=h),
               "PutResourcePolicy": lambda h: ddb.call("PutResourcePolicy", {"ResourceArn": "x"}, ep, _handlers=h),
               "TagResource": lambda h: ddb.call("TagResource", {"ResourceArn": "x"}, ep, _handlers=h),
               "UpdateGlobalTable": lambda h: ddb.call("UpdateGlobalTable", {"GlobalTableName": "t"}, ep, _handlers=h),
               "DeleteItem": lambda h: ddb.call("DeleteItem", {"TableName": "t"}, ep, _handlers=h),
               "a lower-case name": lambda h: ddb.call("updatetable", {"TableName": "t"}, ep, _handlers=h),
               "a trailing space": lambda h: ddb.call("UpdateTable ", {"TableName": "t"}, ep, _handlers=h),
               "an empty name": lambda h: ddb.call("", {"TableName": "t"}, ep, _handlers=h)}
    for label, send in refused.items():
        seen, out = _go(lambda r: (200, b"{}", {}), send=send)
        assert isinstance(out, DdbError) and out.code == "OperationRefused" and seen == [], (label, out, seen)
    # the closed set is exactly the reviewed one (the module check compares it with the IAM grants), and what it holds does go out
    assert ddb.OPERATIONS == frozenset({"DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem", "Query", "BatchGetItem", "BatchWriteItem", "PutItem", "UpdateItem",
                                        "TransactWriteItems", "CreateTable", "UpdateTable", "UpdateTimeToLive", "UpdateContinuousBackups"}), sorted(ddb.OPERATIONS)
    seen, out = _go(lambda r: (200, b"{}", {}))
    assert out == {} and len(seen) == 1
    assert set(migrate.ACTIONS) == {"apply_schema", "create_table", "create_gsi", "delete_gsi"}      # a step names an action, never an operation


@test(False)
def test_main_gives_a_refusal_and_a_self_error_different_exit_codes_and_one_line_each():
    def run_main(argv):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = migrate.main(["migrate.py"] + argv)
        return rc, err.getvalue()
    with tempfile.TemporaryDirectory() as d:
        rc, err = run_main(["--dir", os.path.join(d, "absent")])
        assert rc == 3 and err.startswith("FAILED") and "Traceback" not in err and len(err.splitlines()) == 1, (rc, err)       # unreadable: a self-error
        open(os.path.join(d, "0001_a.json"), "w").write("{")
        rc, err = run_main(["--dir", d])
        assert rc == 3 and err.startswith("FAILED") and len(err.splitlines()) == 1, (rc, err)                                  # not JSON: a self-error
        open(os.path.join(d, "0001_a.json"), "w").write(json.dumps(dict(GOOD, action="drop_everything")))
        rc, err = run_main(["--dir", d])
        assert rc == 1 and err.startswith("REFUSED") and len(err.splitlines()) == 1, (rc, err)                                  # a rule: a refusal
        os.remove(os.path.join(d, "0001_a.json"))
        rc, err = run_main(["--dir", d])
        assert rc == 3 and "no step file" in err, (rc, err)                                                                      # an empty directory is not "nothing to do"
    assert run_main(["--bogus"])[0] == 2


def main(argv):
    if argv[1:] == ["--list"]:
        for fn, _live in TESTS:
            print(fn.__name__)
        return 0
    hermetic = argv[1:] == ["--hermetic"]
    only = argv[2] if len(argv) == 3 and argv[1] == "--only" else None
    run = [fn for fn, live in TESTS if only in (None, fn.__name__) and not (hermetic and live)]
    if not run:
        print("no test named %s" % only, file=sys.stderr)
        return 2
    bad = 0
    for fn in run:
        try:
            fn()
            print("PASS %s" % fn.__name__)
        except (Exception, SystemExit) as e:  # a failing test is reported with its reason, never retried (a stray SystemExit is a failure, not an exit)
            bad += 1
            print("FAIL %s: %s: %s" % (fn.__name__, type(e).__name__, e))
            if os.environ.get("DDB_TEST_FAILFAST"):   # the selftest's mutant runs only need the first red test
                break
    print("migrations: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
