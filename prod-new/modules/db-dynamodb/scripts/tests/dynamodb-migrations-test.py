#!/usr/bin/env python3
"""dynamodb-migrations-test.py [--list | --hermetic | --only TEST]: the migration ledger (dynamodb/bootstrap/migrate.py).

Two kinds of test. HERMETIC ones (no emulator: a scripted fake client, an injected sleep) prove the loader, the bounded index wait and that every
ledger write carries its condition; the module selftest runs them. LIVE ones run against DynamoDB Local inside the compose network (DDB_ENDPOINT)
and prove the ledger behaves: order, recording, the two-runner race, lease takeover, the destructive flag, an edited history. Each interleaving is
built by hand (a hook between claim and apply); the threaded race asserts only an invariant that holds under every interleaving.
The emulator creates an index at once: how long a real index takes to build, and what a build costs, is NOT shown here (README).
"""
import json
import os
import sys
import tempfile
import threading
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "bootstrap"))
import migrate  # noqa: E402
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

    def send(self, op, payload, endpoint=None):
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


class LedgerFake(Fake):
    """A scripted client with a model of the two conditions that matter: a put fails when the item exists, an update fails unless the claim token matches
    a STARTED item. faults[op] is a list of (landed, exception): the request is applied first when landed is true, then the exception is raised."""
    def __init__(self, faults=None):
        super().__init__(lambda k: table_desc(None))
        self.items, self.faults = {}, faults or {}

    def send(self, op, payload, endpoint=None):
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
            if k in self.items:
                raise DdbError("ConditionalCheckFailedException", "exists", {})
            self.items[k] = payload["Item"]
            return {}
        if op == "UpdateItem":
            it, v = self.items.get(k), payload["ExpressionAttributeValues"]
            if not it or it["state"]["S"] != "STARTED" or it.get("claim_token") != v.get(":tok"):
                raise DdbError("ConditionalCheckFailedException", "not yours", {})
            it["state"] = v[":applied"] if ":applied" in v else it["state"]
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
    print("migrations: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
