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
from ddb import call  # noqa: E402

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
def test_every_ledger_write_carries_a_condition():
    fk = Fake(lambda k: table_desc(None))
    env = migrate.Env(send=fk.send, sleep=fk.slept.append, clock=lambda: 1000)
    out = migrate.run([step(1, "a", "create_table", KEYS)], "t", "r1", env=env, actions={"create_table": lambda p, t, e: None})
    assert out == [("0001", "applied")], out
    writes = [(o, p) for o, p in fk.sent if o in ("PutItem", "UpdateItem")]
    assert [o for o, _ in writes] == ["PutItem", "UpdateItem"], writes
    assert "attribute_not_exists(step_id)" in writes[0][1]["ConditionExpression"] and "lease_until < :now" in writes[0][1]["ConditionExpression"]
    assert "runner = :me" in writes[1][1]["ConditionExpression"] and "#st = :started" in writes[1][1]["ConditionExpression"]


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
def test_expired_lease_is_taken_over_and_a_zombie_cannot_record():
    t, seen, acts = new_table(), *counting()
    steps = plan()[:1]
    clock = [10_000]
    env_a = migrate.Env(clock=lambda: clock[0])
    crashed = dict(acts, create_table=lambda p, tb, e: (_ for _ in ()).throw(RuntimeError("runner A died mid-step")))
    raises(RuntimeError, lambda: migrate.run(steps, t, "ra", env=env_a, actions=crashed))
    assert ledger_state(t) == {"0001": "STARTED"}
    clock[0] += 10
    assert migrate.run(steps, t, "rb", env=migrate.Env(clock=lambda: clock[0]), actions=acts) == [("0001", "busy")], "the lease is still live: not taken over"
    clock[0] += migrate.LEASE_S + 1
    assert migrate.run(steps, t, "rb", env=migrate.Env(clock=lambda: clock[0]), actions=acts) == [("0001", "applied")], "the lease expired: B takes over"
    # a zombie: A claims, then B (after A's lease) applies and records; A's own record must be refused
    t2 = new_table()
    clock2 = [50_000]

    def b_takes_over(step_id):
        clock2[0] += migrate.LEASE_S + 1
        assert migrate.run(steps, t2, "rb", env=migrate.Env(clock=lambda: clock2[0]), actions=acts) == [("0001", "applied")]
    e = raises(migrate.MigrationError, lambda: migrate.run(steps, t2, "ra", env=migrate.Env(clock=lambda: clock2[0]), actions=acts, on_claimed=b_takes_over))
    assert "lost its claim" in str(e), e
    assert ledger_state(t2) == {"0001": "APPLIED"}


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
        except Exception as e:  # a failing test is reported with its reason, never retried
            bad += 1
            print("FAIL %s: %s: %s" % (fn.__name__, type(e).__name__, e))
    print("migrations: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
