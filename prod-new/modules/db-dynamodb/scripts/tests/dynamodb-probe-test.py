#!/usr/bin/env python3
"""dynamodb-probe-test.py [--list | --hermetic | --only TEST]: the state probe (dynamodb/bootstrap/probe.py) and the series contract (observability/required-metrics.txt).

HERMETIC tests (a scripted fake of the API, no emulator) prove what the probe reports for every state, including the ones the emulator can never show (a table that is not ACTIVE,
a point-in-time recovery setting): the module selftest runs them and mutates probe.py against them. LIVE tests run against DynamoDB Local inside the compose network
(DDB_ENDPOINT) and produce each state-based alert's condition FOR REAL, then compare the exported value with it: a table that does not exist, an index mid-creation and
mid-deletion (DynamoDB Local shows CREATING for about a second after UpdateTable, longer with more data; the probe reads right after the call), a deleted index (set drift),
deletion protection and TTL changed behind the declaration, a migration step left STARTED with an expired lease, a step released by a failed action, a pending step, an edited
history, an orphan ledger row, and an endpoint that does not answer. A live test that never SEES the transient state (the emulator finished the build before DescribeTable showed it) is reported SKIP, counted in the footer, never a pass and never retried; the value is asserted only when DescribeTable shows the state before AND after the probe read.
What this does NOT prove: that the SERVICE reports the same fields in the same way (README, "Probe series"), and any client-metrics series (contract only).
"""
import json
import os
import re
import sys
import tempfile
import time
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.join(HERE, "..", "..")
sys.path.insert(0, os.path.join(MOD, "dynamodb", "bootstrap"))
import apply_tables  # noqa: E402
import ddb  # noqa: E402
import migrate  # noqa: E402
import probe  # noqa: E402
from ddb import DdbError, call  # noqa: E402

TESTS = []   # (function, live)
SCHEMA = apply_tables.load(migrate.SCHEMA_PATH)
NOW = 1_800_000_000


def test(live):
    def deco(fn):
        TESTS.append((fn, live))
        return fn
    return deco


def parse(text):
    """{(name, frozenset(label items)): float} of a Prometheus text exposition; # lines are skipped."""
    out = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r'([a-z_]+)(?:\{(.*)\})? (\S+)', line)
        assert m, "unparseable line %r" % line
        labels = frozenset(re.findall(r'(\w+)="((?:[^"\\]|\\.)*)"', m.group(2) or ""))
        out[(m.group(1), labels)] = float(m.group(3))
    return out


def val(m, name, **labels):
    """The ONE series of `name` carrying at least `labels`; None when there is none."""
    want = set(labels.items())
    hit = [v for (n, l), v in m.items() if n == name and want <= set(l)]
    assert len(hit) <= 1, "%s%s matches %d series" % (name, labels, len(hit))
    return hit[0] if hit else None


def names(m):
    return {n for n, _l in m}


def sch_for(table, **over):
    d = json.loads(json.dumps(SCHEMA))
    d["table_name"] = table
    d.update(over)
    return d


KEYS = {"key_schema": SCHEMA["key_schema"], "attribute_definitions": SCHEMA["attribute_definitions"]}


def step(num, name="create", action="create_table", params=None, destructive=False):
    return {"step": "%04d" % num, "name": name, "action": action, "destructive": destructive, "params": params if params is not None else dict(KEYS)}


def steps3():
    return [step(1), step(2, "second"), step(3, "third")]


def scrape(read, sch, steps, now=NOW):
    return parse(probe.probe(read, sch, steps, now))


live_read = probe.reader()


def new_table(prefix="prb"):
    return prefix + uuid.uuid4().hex[:10]


# ---------------------------------------------------------------------------------------------------------------- hermetic: a scripted fake of the API
class Fake:
    """Answers the five reads the probe makes; `ops` records every call. Each field is the response (or a DdbError to raise) for that operation."""
    def __init__(self, table=None, ttl="ok", pitr="absent", ledger=None):
        self.ops, self.table, self.ttl, self.pitr, self.ledger = [], table, ttl, pitr, ledger

    def __call__(self, op, payload):
        self.ops.append((op, payload.get("TableName")))
        t = payload["TableName"]
        if t.endswith(migrate.LEDGER_SUFFIX):
            if self.ledger is None:
                raise DdbError("ResourceNotFoundException", "no ledger", {})
            if op == "DescribeTable":
                return {"Table": {"TableStatus": "ACTIVE"}}
            return {"Item": self.ledger.get(payload["Key"]["step_id"]["S"])} if self.ledger.get(payload["Key"]["step_id"]["S"]) else {}
        if op == "DescribeTable":
            if self.table is None:
                raise DdbError("ResourceNotFoundException", "no table", {})
            return {"Table": self.table}
        if op == "DescribeTimeToLive":
            return {"TimeToLiveDescription": self.ttl if isinstance(self.ttl, dict) else {"TimeToLiveStatus": "ENABLED", "AttributeName": SCHEMA["ttl"]["attribute"]}}
        if op == "DescribeContinuousBackups":
            if self.pitr == "absent":
                raise DdbError("UnknownOperationException", "unknown", {})
            if isinstance(self.pitr, DdbError):
                raise self.pitr
            return {"ContinuousBackupsDescription": {"PointInTimeRecoveryDescription": {"PointInTimeRecoveryStatus": self.pitr}}}
        raise AssertionError("the probe sent %s" % op)


def good_table(**over):
    d = {"TableName": SCHEMA["table_name"], "TableStatus": "ACTIVE", "KeySchema": SCHEMA["key_schema"], "ItemCount": 7, "TableSizeBytes": 700,
         "BillingModeSummary": {"BillingMode": SCHEMA["billing_mode"]}, "DeletionProtectionEnabled": SCHEMA["deletion_protection"],
         "GlobalSecondaryIndexes": [dict(g, IndexStatus="ACTIVE") for g in SCHEMA["global_secondary_indexes"]]}
    d.update(over)
    return d


def row(step_id, state, lease=0, checksum="x", files="{}"):
    return {"state": {"S": state}, "lease_until": {"N": str(lease)}, "checksum": {"S": checksum}, "files": {"S": files}, "step_id": {"S": step_id}}


def drift(m, setting):
    return val(m, "dynamodb_setting_drift", setting=setting)


@test(False)
def test_render_is_prometheus_text_with_one_help_and_type_per_family():
    text = probe.probe(Fake(good_table(), ledger={}), SCHEMA, steps3(), NOW)
    fams = [n for n, _t, _h in probe.FAMILIES]
    for f in fams:
        assert text.count("# HELP %s " % f) == 1 and text.count("# TYPE %s gauge\n" % f) == 1, f
    assert text.endswith("\n") and "\n\n" not in text
    order = [l.split()[2] for l in text.splitlines() if l.startswith("# HELP")]
    assert order == fams, order
    assert probe.render([("dynamodb_table_present", {"table": 'a"b\\c'}, 1)]).splitlines()[2] == 'dynamodb_table_present{table="a\\"b\\\\c"} 1'


@test(False)
def test_a_healthy_table_is_active_and_has_no_drift():
    m = scrape(Fake(good_table(), ledger={"0001": row("0001", "APPLIED")}), SCHEMA, [step(1)])
    t = SCHEMA["table_name"]
    assert val(m, "dynamodb_probe_up") == 1 and val(m, "dynamodb_probe_scrape_timestamp_seconds") == NOW
    assert val(m, "dynamodb_table_present", table=t) == 1 and val(m, "dynamodb_table_active", table=t) == 1
    assert val(m, "dynamodb_table_items") == 7 and val(m, "dynamodb_table_size_bytes") == 700
    assert val(m, "dynamodb_index_active", index="gsi1_order_id") == 1
    for s in ("key_schema", "billing_mode", "indexes", "ttl", "deletion_protection"):
        assert drift(m, s) == 0 and val(m, "dynamodb_setting_reported", setting=s) == 1, s


@test(False)
def test_a_table_that_is_not_active_is_reported_not_active():
    for status in ("CREATING", "UPDATING", "DELETING", "ARCHIVING", "INACCESSIBLE_ENCRYPTION_CREDENTIALS"):
        m = scrape(Fake(good_table(TableStatus=status), ledger={}), SCHEMA, [], NOW)
        assert val(m, "dynamodb_table_present") == 1 and val(m, "dynamodb_table_active") == 0, status


@test(False)
def test_a_missing_table_has_present_0_and_no_drift_series():
    m = scrape(Fake(None, ledger={}), SCHEMA, [], NOW)
    assert val(m, "dynamodb_probe_up") == 1 and val(m, "dynamodb_table_present") == 0 and val(m, "dynamodb_table_active") == 0
    assert not {"dynamodb_setting_drift", "dynamodb_index_active", "dynamodb_table_items"} & names(m)


@test(False)
def test_an_index_that_is_not_active_is_reported_per_index():
    for status, want in (("ACTIVE", 1), ("CREATING", 0), ("UPDATING", 0), ("DELETING", 0)):
        m = scrape(Fake(good_table(GlobalSecondaryIndexes=[{"IndexName": "gsi1_order_id", "IndexStatus": status}]), ledger={}), SCHEMA, [], NOW)
        assert val(m, "dynamodb_index_active", index="gsi1_order_id") == want, status
    m = scrape(Fake(good_table(GlobalSecondaryIndexes=[{"IndexName": "gsi1_order_id"}]), ledger={}), SCHEMA, [], NOW)
    assert val(m, "dynamodb_index_active", index="gsi1_order_id") == 1   # a response with no IndexStatus is ACTIVE (apply_tables reads it the same way)


@test(False)
def test_each_declared_setting_that_differs_is_flagged_alone():
    cases = (("deletion_protection", good_table(DeletionProtectionEnabled=False), {}), ("billing_mode", good_table(BillingModeSummary={"BillingMode": "PROVISIONED"}), {}),
             ("key_schema", good_table(KeySchema=[{"AttributeName": "PK", "KeyType": "HASH"}]), {}), ("indexes", good_table(GlobalSecondaryIndexes=[]), {}),
             ("indexes", good_table(GlobalSecondaryIndexes=[dict(good_table()["GlobalSecondaryIndexes"][0], KeySchema=[{"AttributeName": "GSI1PK", "KeyType": "HASH"}])]), {}),
             ("indexes", good_table(GlobalSecondaryIndexes=[dict(good_table()["GlobalSecondaryIndexes"][0], Projection={"ProjectionType": "ALL"})]), {}),
             ("indexes", good_table(GlobalSecondaryIndexes=[dict(good_table()["GlobalSecondaryIndexes"][0], Projection={"ProjectionType": "INCLUDE", "NonKeyAttributes": ["other"]})]), {}),
             ("indexes", good_table(GlobalSecondaryIndexes=good_table()["GlobalSecondaryIndexes"] + [{"IndexName": "extra", "IndexStatus": "ACTIVE"}]), {}),
             ("ttl", good_table(), {"ttl": {"TimeToLiveStatus": "DISABLED"}}), ("ttl", good_table(), {"ttl": {"TimeToLiveStatus": "ENABLED", "AttributeName": "other"}}))
    for setting, tbl, kw in cases:
        m = scrape(Fake(tbl, ledger={}, **kw), SCHEMA, [], NOW)
        assert drift(m, setting) == 1, setting
        assert [s for s in ("key_schema", "billing_mode", "indexes", "ttl", "deletion_protection") if drift(m, s) == 1] == [setting], setting
    m = scrape(Fake(good_table(), ledger={}, ttl={"TimeToLiveStatus": "ENABLING", "AttributeName": SCHEMA["ttl"]["attribute"]}), SCHEMA, [], NOW)
    assert drift(m, "ttl") == 0   # ENABLING is on its way to the declared state


@test(False)
def test_point_in_time_recovery_not_reported_has_no_drift_series_and_reported_drift_is_flagged():
    m = scrape(Fake(good_table(), ledger={}, pitr="absent"), SCHEMA, [], NOW)
    assert val(m, "dynamodb_setting_reported", setting="point_in_time_recovery") == 0 and drift(m, "point_in_time_recovery") is None
    assert val(m, "dynamodb_probe_up") == 1
    for status, want in (("ENABLED", 0), ("DISABLED", 1)):
        m = scrape(Fake(good_table(), ledger={}, pitr=status), SCHEMA, [], NOW)
        assert val(m, "dynamodb_setting_reported", setting="point_in_time_recovery") == 1 and drift(m, "point_in_time_recovery") == want, status
    m = scrape(Fake(good_table(), ledger={}, pitr=DdbError("AccessDeniedException", "denied", {})), SCHEMA, [], NOW)
    assert val(m, "dynamodb_probe_up") == 0   # a denied read is a failed read, never "not reported"


@test(False)
def test_ledger_states_are_counted_by_lease_and_release():
    st = [step(i) for i in range(1, 6)]
    led = {"0001": row("0001", "APPLIED", checksum=migrate.fingerprint(st[0])[0]), "0002": row("0002", "STARTED", lease=NOW + 100), "0003": row("0003", "STARTED", lease=NOW - 1),
           "0004": row("0004", "STARTED", lease=0)}
    m = scrape(Fake(good_table(), ledger=led), SCHEMA, st, NOW)
    got = {s: val(m, "dynamodb_migration_steps", state=s) for s in probe.STEP_STATES}
    assert got == {"applied": 1, "pending": 1, "started_live": 1, "started_expired": 1, "released": 1}, got
    assert val(m, "dynamodb_migration_ledger_present") == 1 and val(m, "dynamodb_migration_checksum_mismatch") == 0 and val(m, "dynamodb_migration_orphan_rows") == 0
    led["0002"]["lease_until"] = {"N": str(NOW)}   # migrate._claim takes a step over only when lease_until < now: equal is still live
    assert val(scrape(Fake(good_table(), ledger=led), SCHEMA, st, NOW), "dynamodb_migration_steps", state="started_live") == 1


@test(False)
def test_an_edited_history_and_an_orphan_row_are_flagged():
    st = [step(1), step(2)]
    led = {"0001": row("0001", "APPLIED", checksum="not-the-fingerprint"), "0002": row("0002", "APPLIED", checksum=migrate.fingerprint(st[1])[0])}
    m = scrape(Fake(good_table(), ledger=led), SCHEMA, st, NOW)
    assert val(m, "dynamodb_migration_checksum_mismatch") == 1 and val(m, "dynamodb_migration_orphan_rows") == 0
    led["0003"] = row("0003", "APPLIED")
    m = scrape(Fake(good_table(), ledger=led), SCHEMA, st, NOW)
    assert val(m, "dynamodb_migration_orphan_rows") == 1
    # a STARTED row is never a mismatch (its action has not run), and a pending step needs no fingerprint
    assert val(scrape(Fake(good_table(), ledger={"0001": row("0001", "STARTED", lease=NOW + 5, checksum="other")}), SCHEMA, st, NOW), "dynamodb_migration_checksum_mismatch") == 0


@test(False)
def test_no_ledger_means_every_declared_step_is_pending():
    m = scrape(Fake(good_table(), ledger=None), SCHEMA, steps3(), NOW)
    assert val(m, "dynamodb_migration_ledger_present") == 0 and val(m, "dynamodb_migration_steps", state="pending") == 3
    assert [val(m, "dynamodb_migration_steps", state=s) for s in ("applied", "started_live", "started_expired", "released")] == [0, 0, 0, 0]


@test(False)
def test_a_failed_read_is_probe_up_0_and_nothing_else():
    def boom(op, payload):
        raise DdbError("AccessDeniedException", "denied", {})
    m = scrape(boom, SCHEMA, steps3(), NOW)
    assert m == {("dynamodb_probe_up", frozenset()): 0.0, ("dynamodb_probe_scrape_timestamp_seconds", frozenset()): float(NOW)}, m

    def down(op, payload):
        raise ConnectionRefusedError("refused")
    assert scrape(down, SCHEMA, steps3(), NOW) == m


@test(False)
def test_a_malformed_ledger_row_is_probe_up_0_not_a_crash():
    st = [step(1)]
    for rows in ({"0001": {"state": {"S": "STARTED"}, "step_id": {"S": "0001"}}},                                   # no lease_until
                 {"0001": {"state": {"S": "APPLIED"}, "step_id": {"S": "0001"}}},                                   # no checksum: the change detection raises
                 {"0001": {"state": {"S": "STARTED"}, "lease_until": {"N": "soon"}, "step_id": {"S": "0001"}}}):    # not a number
        m = scrape(Fake(good_table(), ledger=rows), SCHEMA, st, NOW)
        assert val(m, "dynamodb_probe_up") == 0 and "dynamodb_migration_steps" not in names(m), rows


@test(False)
def test_the_probe_only_reads_and_never_scans():
    f = Fake(good_table(), ledger={"0001": row("0001", "APPLIED")})
    scrape(f, SCHEMA, steps3(), NOW)
    ops = {o for o, _t in f.ops}
    assert ops <= {"DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem"}, ops
    assert {t for o, t in f.ops if o == "GetItem"} == {SCHEMA["table_name"] + migrate.LEDGER_SUFFIX}


@test(False)
def test_the_reader_sends_only_the_four_reads_and_refuses_everything_else():
    sent = []

    def send(op, payload, endpoint, timeout=None):
        sent.append((op, endpoint))
        return {}
    rd = probe.reader("http://dynamodb:8000", send=send)
    for op in ("DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem"):
        rd(op, {"TableName": "t"})
    assert sent == [(o, "http://dynamodb:8000") for o in ("DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem")], sent
    for op in ("PutItem", "UpdateTable", "DeleteTable", "Query", "Sc" + "an"):
        try:
            rd(op, {"TableName": "t"})
        except ValueError:
            continue
        raise AssertionError("the reader forwarded %s" % op)
    assert len(sent) == 4


# ---------------------------------------------------------------------------------------------------------------- live: the real states, produced and read
def applied_table(**over):
    t = new_table()
    sch = sch_for(t, **over)
    apply_tables.apply(sch, None)
    return t, sch


@test(True)
def test_live_healthy_scrape_has_every_required_series_and_no_drift():
    t, sch = applied_table()
    migrate.run([step(1)], t, "r1")
    m = scrape(live_read, sch, [step(1)], int(time.time()))
    req = [l.split("#")[0].split()[0] for l in open(os.path.join(MOD, "dynamodb", "observability", "required-metrics.txt"), encoding="utf-8").read().splitlines() if l.strip() and not l.lstrip().startswith("#")]
    assert req and set(req) <= names(m), "required but absent from a scrape: %s" % sorted(set(req) - names(m))
    assert val(m, "dynamodb_probe_up") == 1 and val(m, "dynamodb_table_active", table=t) == 1 and val(m, "dynamodb_index_active", index="gsi1_order_id") == 1
    for s in ("key_schema", "billing_mode", "indexes", "ttl", "deletion_protection"):
        assert drift(m, s) == 0, s
    assert val(m, "dynamodb_setting_reported", setting="point_in_time_recovery") == 0 and drift(m, "point_in_time_recovery") is None   # DescribeContinuousBackups is not implemented
    assert val(m, "dynamodb_migration_steps", state="applied") == 1 and val(m, "dynamodb_migration_ledger_present") == 1


@test(True)
def test_live_a_table_that_does_not_exist_is_present_0():
    m = scrape(live_read, sch_for(new_table()), [step(1)], int(time.time()))
    t = [v for (n, _l), v in m.items() if n == "dynamodb_table_present"]
    assert t == [0.0] and val(m, "dynamodb_probe_up") == 1 and val(m, "dynamodb_table_active") == 0 and val(m, "dynamodb_migration_ledger_present") == 0


def table_with_items(n=300):
    """A table with the declared keys and n items of ~20 KB carrying the index key attributes, and NO index yet (an index added afterwards backfills for a moment)."""
    t = new_table()
    call("CreateTable", {"TableName": t, "KeySchema": SCHEMA["key_schema"], "AttributeDefinitions": SCHEMA["attribute_definitions"][:2], "BillingMode": "PAY_PER_REQUEST"})
    for i in range(n):
        call("PutItem", {"TableName": t, "Item": {"PK": {"S": "C#%d" % i}, "SK": {"S": "O#1"}, "GSI1PK": {"S": "G#%d" % i}, "GSI1SK": {"S": "O"}, "pad": {"S": "x" * 20000}}})
    return t


def add_index(t):
    call("UpdateTable", {"TableName": t, "AttributeDefinitions": SCHEMA["attribute_definitions"], "GlobalSecondaryIndexUpdates": [{"Create": SCHEMA["global_secondary_indexes"][0]}]})


def idx(m):
    return val(m, "dynamodb_index_active", index="gsi1_order_id")


class Skip(Exception):
    """The state this test needs was never observed: reported as SKIP and counted, never a silent pass and never a failure of the probe."""


def raw_index(t):
    d = call("DescribeTable", {"TableName": t})["Table"]
    return [g.get("IndexStatus") for g in d.get("GlobalSecondaryIndexes", []) if g["IndexName"] == "gsi1_order_id"]


def observe(t, sch, want, after):
    """Right after `after` ran, wait (50 ms polls, 5 s at most) until DescribeTable itself shows the index in state `want`; then bracket ONE probe read between two raw reads.
    The probe's value is asserted only when both raw reads show `want` (the state held across the probe). If the build finished before it was ever seen, Skip."""
    for _ in range(100):
        st = raw_index(t)
        if st == [want]:
            m = scrape(live_read, sch, [], int(time.time()))
            if raw_index(t) == [want]:
                return m
            raise Skip("window not observed: the %s state ended during the probe read" % want)
        if (want == "CREATING" and st == ["ACTIVE"]) or (want == "DELETING" and not st):
            break   # the build or the delete finished before DescribeTable ever showed the transient state
        time.sleep(0.05)
    raise Skip("window not observed: DescribeTable never showed the index %s" % want)


def wait_active(t, sch):
    for _ in range(150):
        if idx(scrape(live_read, sch, [], int(time.time()))) == 1:
            return
        time.sleep(0.2)
    raise AssertionError("the index never became ACTIVE")


@test(True)
def test_live_an_index_in_creation_is_not_active_and_becomes_active():
    t = table_with_items()
    sch = sch_for(t)
    add_index(t)
    m = observe(t, sch, "CREATING", None)   # the emulator shows CREATING for about a second on this much data
    assert idx(m) == 0, "DescribeTable showed CREATING before and after the probe read, the probe said %s" % idx(m)
    assert drift(m, "indexes") == 0 and val(m, "dynamodb_table_active") == 1   # the emulator keeps TableStatus ACTIVE while an index builds: only the index series shows it
    wait_active(t, sch)


@test(True)
def test_live_a_deleted_index_is_deleting_then_set_drift():
    t = table_with_items(20)
    sch = sch_for(t)
    add_index(t)
    wait_active(t, sch)
    call("UpdateTable", {"TableName": t, "GlobalSecondaryIndexUpdates": [{"Delete": {"IndexName": "gsi1_order_id"}}]})
    m = observe(t, sch, "DELETING", None)
    assert idx(m) == 0 and drift(m, "indexes") == 0, "DescribeTable showed DELETING before and after the probe read, the probe said %s" % idx(m)
    for _ in range(150):
        time.sleep(0.2)
        m = scrape(live_read, sch, [], int(time.time()))
        if idx(m) is None:
            break
    else:
        raise AssertionError("the index never disappeared")
    assert drift(m, "indexes") == 1 and val(m, "dynamodb_index_active") is None


@test(True)
def test_live_an_index_with_another_key_schema_or_projection_is_set_drift():
    t = table_with_items(5)
    other = dict(SCHEMA["global_secondary_indexes"][0], Projection={"ProjectionType": "ALL"})   # same name, another projection
    call("UpdateTable", {"TableName": t, "AttributeDefinitions": SCHEMA["attribute_definitions"], "GlobalSecondaryIndexUpdates": [{"Create": other}]})
    sch = sch_for(t)
    wait_active(t, sch)
    assert drift(scrape(live_read, sch, [], int(time.time())), "indexes") == 1
    t2 = table_with_items(5)
    other2 = dict(SCHEMA["global_secondary_indexes"][0], KeySchema=[{"AttributeName": "GSI1PK", "KeyType": "HASH"}])   # same name, another key schema
    call("UpdateTable", {"TableName": t2, "AttributeDefinitions": SCHEMA["attribute_definitions"], "GlobalSecondaryIndexUpdates": [{"Create": other2}]})
    sch2 = sch_for(t2)
    wait_active(t2, sch2)
    assert drift(scrape(live_read, sch2, [], int(time.time())), "indexes") == 1
    t3, sch3 = applied_table()
    assert drift(scrape(live_read, sch3, [], int(time.time())), "indexes") == 0   # the declared index, applied by the converge, is not drift


@test(True)
def test_live_a_malformed_ledger_row_is_probe_up_0():
    t = new_table()
    ledger = migrate.ensure_ledger(t, migrate.Env())
    call("PutItem", {"TableName": ledger, "Item": {"step_id": {"S": "0001"}, "state": {"S": "STARTED"}}})   # a STARTED row without lease_until
    m = scrape(live_read, sch_for(t), [step(1)], int(time.time()))
    assert val(m, "dynamodb_probe_up") == 0 and "dynamodb_migration_steps" not in names(m)


@test(True)
def test_live_settings_changed_behind_the_declaration_are_drift_and_the_converge_clears_it():
    t, sch = applied_table()
    call("UpdateTable", {"TableName": t, "DeletionProtectionEnabled": False})
    call("UpdateTimeToLive", {"TableName": t, "TimeToLiveSpecification": {"Enabled": False, "AttributeName": SCHEMA["ttl"]["attribute"]}})
    m = scrape(live_read, sch, [], int(time.time()))
    assert drift(m, "deletion_protection") == 1 and drift(m, "ttl") == 1 and drift(m, "indexes") == 0 and drift(m, "key_schema") == 0
    assert drift(scrape(live_read, sch_for(t, billing_mode="PROVISIONED"), [], int(time.time())), "billing_mode") == 1   # the declaration moved, the live table did not
    apply_tables.apply(sch, None)
    m = scrape(live_read, sch, [], int(time.time()))
    assert drift(m, "deletion_protection") == 0 and drift(m, "ttl") == 0


@test(True)
def test_live_a_step_left_started_with_an_expired_lease_is_started_expired():
    t = new_table()
    env = migrate.Env(clock=lambda: time.time() - 5000)   # a runner whose lease ran out long ago and which never came back
    ledger = migrate.ensure_ledger(t, env)
    st = step(1)
    assert migrate._claim(ledger, st, "dead-runner", env)
    m = scrape(live_read, sch_for(t), [st, step(2)], int(time.time()))
    assert val(m, "dynamodb_migration_steps", state="started_expired") == 1 and val(m, "dynamodb_migration_steps", state="pending") == 1
    assert val(m, "dynamodb_migration_steps", state="started_live") == 0 and val(m, "dynamodb_migration_steps", state="released") == 0
    # and the same row with a live lease is not an alert condition
    t2 = new_table()
    ledger2 = migrate.ensure_ledger(t2, migrate.Env())
    assert migrate._claim(ledger2, st, "live-runner", migrate.Env())
    m2 = scrape(live_read, sch_for(t2), [st], int(time.time()))
    assert val(m2, "dynamodb_migration_steps", state="started_live") == 1 and val(m2, "dynamodb_migration_steps", state="started_expired") == 0


@test(True)
def test_live_a_failed_action_leaves_a_released_step():
    t = new_table()

    def boom(params, table, env):
        raise migrate.MigrationError("the action failed")
    try:
        migrate.run([step(1)], t, "r1", actions=dict(migrate.ACTION_FUNCS, create_table=boom))
        raise AssertionError("run did not fail")
    except migrate.MigrationError:
        pass
    m = scrape(live_read, sch_for(t), [step(1), step(2)], int(time.time()))
    assert val(m, "dynamodb_migration_steps", state="released") == 1 and val(m, "dynamodb_migration_steps", state="started_expired") == 0
    assert val(m, "dynamodb_migration_steps", state="applied") == 0 and val(m, "dynamodb_migration_steps", state="pending") == 1


@test(True)
def test_live_applied_and_pending_steps_are_counted_from_the_ledger():
    t, sch = applied_table()
    plan = steps3()
    migrate.run(plan[:2], t, "r1")
    m = scrape(live_read, sch, plan, int(time.time()))
    assert [val(m, "dynamodb_migration_steps", state=s) for s in ("applied", "pending")] == [2, 1]
    assert val(m, "dynamodb_migration_checksum_mismatch") == 0 and val(m, "dynamodb_migration_orphan_rows") == 0


@test(True)
def test_live_an_edited_history_and_a_deleted_step_file_are_flagged():
    t, sch = applied_table()
    plan = steps3()
    migrate.run(plan, t, "r1")
    edited = [dict(plan[0], params=dict(KEYS, billing_mode="PROVISIONED"))] + plan[1:]
    m = scrape(live_read, sch, edited, int(time.time()))
    assert val(m, "dynamodb_migration_checksum_mismatch") == 1 and val(m, "dynamodb_migration_orphan_rows") == 0
    m = scrape(live_read, sch, plan[:2], int(time.time()))   # the third step file was deleted: its row is beyond the last file
    assert val(m, "dynamodb_migration_orphan_rows") == 1 and val(m, "dynamodb_migration_checksum_mismatch") == 0


@test(True)
def test_live_item_count_and_size_follow_the_table():
    t, sch = applied_table()
    for i in range(5):
        call("PutItem", {"TableName": t, "Item": {"PK": {"S": "C#%d" % i}, "SK": {"S": "O#1"}, "pad": {"S": "x" * 1000}}})
    m = scrape(live_read, sch, [], int(time.time()))
    assert val(m, "dynamodb_table_items") == 5 and val(m, "dynamodb_table_size_bytes") >= 5000


@test(True)
def test_live_an_endpoint_that_does_not_answer_is_probe_up_0():
    m = scrape(probe.reader("http://127.0.0.1:9"), sch_for(new_table()), [step(1)], int(time.time()))
    assert set(n for n, _l in m) == {"dynamodb_probe_up", "dynamodb_probe_scrape_timestamp_seconds"} and val(m, "dynamodb_probe_up") == 0


@test(True)
def test_live_main_writes_the_out_file_whole_and_the_text_parses():
    t, sch = applied_table()
    with tempfile.TemporaryDirectory() as d:
        out = os.path.join(d, "dynamodb.prom")
        rc = probe.main(["probe.py", "--endpoint", ddb.ENDPOINT, "--table", t, "--out", out])
        assert rc == 0 and sorted(os.listdir(d)) == ["dynamodb.prom"], os.listdir(d)
        m = parse(open(out, encoding="utf-8").read())
    assert val(m, "dynamodb_probe_up") == 1 and val(m, "dynamodb_table_active", table=t) == 1 and val(m, "dynamodb_migration_steps", state="pending") == 1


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
    bad, skipped = 0, 0
    for fn in run:
        try:
            fn()
            print("PASS %s" % fn.__name__)
        except Skip as e:
            skipped += 1
            print("SKIP %s: %s" % (fn.__name__, e))
        except (Exception, SystemExit) as e:  # a failing test is reported with its reason, never retried
            bad += 1
            print("FAIL %s: %s: %s" % (fn.__name__, type(e).__name__, e))
            if os.environ.get("DDB_TEST_FAILFAST"):   # the selftest's mutant runs only need the first red test
                break
    print("probe: %d ok, %d failed, %d skipped" % (len(run) - bad - skipped, bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
