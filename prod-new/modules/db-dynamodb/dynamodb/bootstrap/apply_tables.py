#!/usr/bin/env python3
"""apply_tables.py [--endpoint URL] [--schema FILE] - idempotent create/update of the table definition against the EMULATOR.

Reads schemas/orders.table.json and brings the emulator to it:
  absent                      -> CreateTable (billing mode, GSI, deletion protection), then TTL, then point-in-time recovery
  present, same key schema    -> adds a missing GSI, sets TTL / deletion protection / PITR when they differ, else changes nothing
  present, different key schema -> REFUSED (exit 1): a key schema is immutable, a change is a new table plus a backfill
Prints one line per step: `create`, `update`, `unchanged`, or `emulator-ignored` for a setting the emulator does not apply.
The key design and billing rule live in the file; point-in-time recovery and deletion protection are CONTRACT here: the
emulator may accept or ignore them, only the service enforces them (README).
"""
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ddb import DdbError, call  # noqa: E402


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def validate_schema(schema):
    """The settings of the schema file this runner will push, checked where they are used (the module check reads the same file): a table NAME (never an ARN), the protections
    declared ON (deletion protection, point-in-time recovery, TTL), an on-demand table (no capacity is ever sent), no ALL projection. Anything else is REFUSED, nothing sent."""
    bad = []
    if not isinstance(schema, dict):
        raise SystemExit("REFUSED: the schema file holds one JSON object")
    if not isinstance(schema.get("table_name"), str) or not re.fullmatch(r"[A-Za-z0-9_.-]{3,255}", schema["table_name"]):
        bad.append("table_name must be a table name of [A-Za-z0-9_.-], 3 to 255 characters (an ARN is never a name)")
    if schema.get("deletion_protection") is not True:
        bad.append("deletion_protection must be true")
    if schema.get("point_in_time_recovery") is not True:
        bad.append("point_in_time_recovery must be true")
    if not isinstance(schema.get("ttl"), dict) or schema["ttl"].get("enabled") is not True or not isinstance(schema["ttl"].get("attribute"), str):
        bad.append("ttl must be enabled with an attribute name")
    if schema.get("billing_mode") != "PAY_PER_REQUEST":
        bad.append("billing_mode must be PAY_PER_REQUEST (this runner sends no capacity)")
    gsis = schema.get("global_secondary_indexes")
    if not isinstance(gsis, list) or any(not isinstance(g, dict) or g.get("Projection", {}).get("ProjectionType") not in ("KEYS_ONLY", "INCLUDE") or "ProvisionedThroughput" in g for g in gsis):
        bad.append("every index needs a KEYS_ONLY or INCLUDE projection and no ProvisionedThroughput")
    if bad:
        raise SystemExit("REFUSED: the schema file is not applied: " + "; ".join(bad))


def _backups(name, endpoint):
    """The point-in-time-recovery status of an existing table, or None when the emulator does not implement the call (only that code is ignorable)."""
    try:
        d = call("DescribeContinuousBackups", {"TableName": name}, endpoint)["ContinuousBackupsDescription"]
    except DdbError as e:
        if e.code != "UnknownOperationException":
            raise
        return None
    return d.get("PointInTimeRecoveryDescription", {}).get("PointInTimeRecoveryStatus")


def lowerings(schema, live, pitr_status):
    """What applying `schema` onto the LIVE table would LOWER: deletion protection, point-in-time recovery, SSE, or the billing mode (any switch: both directions cost, and this runner
    never changes it). Read from the live description, not from the file: the static rule on the file is not the runner's protection. Empty when nothing would be lowered."""
    out = []
    if live.get("DeletionProtectionEnabled") and schema.get("deletion_protection") is not True:
        out.append("deletion protection is ON and the schema turns it off")
    if pitr_status in ("ENABLED", "ENABLING") and schema.get("point_in_time_recovery") is not True:
        out.append("point-in-time recovery is ON and the schema turns it off")
    if live.get("SSEDescription", {}).get("Status") in ("ENABLED", "ENABLING") and schema.get("sse_enabled", True) is not True:
        out.append("server-side encryption is ON and the schema turns it off")
    mode = live.get("BillingModeSummary", {}).get("BillingMode")
    if mode is not None and mode != schema.get("billing_mode"):
        out.append("the billing mode is %s and the schema says %s (this runner never switches it)" % (mode, schema.get("billing_mode")))
    return out


def settle(table, endpoint):
    """Wait until the table and every index are ACTIVE (the service takes seconds to minutes; the emulator is immediate)."""
    for _ in range(100):
        d = call("DescribeTable", {"TableName": table}, endpoint)["Table"]
        if d["TableStatus"] == "ACTIVE" and all(g.get("IndexStatus", "ACTIVE") == "ACTIVE" for g in d.get("GlobalSecondaryIndexes", [])):
            return d
        time.sleep(0.2)
    raise SystemExit("table %s did not become ACTIVE" % table)


def apply(schema, endpoint):
    validate_schema(schema)
    name = schema["table_name"]
    steps = []
    try:
        cur = call("DescribeTable", {"TableName": name}, endpoint)["Table"]
    except DdbError as e:
        if e.code != "ResourceNotFoundException":
            raise
        cur = None
    fresh = cur is None
    if cur is None:
        req = {"TableName": name, "KeySchema": schema["key_schema"], "AttributeDefinitions": schema["attribute_definitions"],
               "BillingMode": schema["billing_mode"], "GlobalSecondaryIndexes": schema["global_secondary_indexes"],
               "DeletionProtectionEnabled": schema["deletion_protection"]}
        try:
            call("CreateTable", req, endpoint)
            steps.append("create table %s" % name)
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # another runner created it first: carry on and verify it below; anything else is real
            steps.append("table %s created by another runner" % name)
        cur = settle(name, endpoint)
    pre_pitr = None if fresh else _backups(name, endpoint)   # the live state BEFORE any write of this run
    low = lowerings(schema, cur, pre_pitr)
    if low:
        raise SystemExit("REFUSED: applying the schema would lower a protection of the live table %s: %s; apply_schema never lowers one (there is no destructive path for it either)" % (name, "; ".join(low)))
    if cur["KeySchema"] != schema["key_schema"]:
        raise SystemExit("REFUSED: %s exists with another key schema %s; a key schema is immutable (new table + backfill)" % (name, cur["KeySchema"]))
    have = {g["IndexName"] for g in cur.get("GlobalSecondaryIndexes", [])}
    for g in schema["global_secondary_indexes"]:
        for live in cur.get("GlobalSecondaryIndexes", []):
            if live["IndexName"] == g["IndexName"] and (("KeySchema" in live and live["KeySchema"] != g["KeySchema"])
                                                       or ("Projection" in live and live["Projection"].get("ProjectionType") != g["Projection"]["ProjectionType"])):
                raise SystemExit("REFUSED: index %s exists with another definition than the schema's; an index is immutable (drop and add under a new name)" % g["IndexName"])
    for g in schema["global_secondary_indexes"]:
        if g["IndexName"] not in have:
            call("UpdateTable", {"TableName": name, "AttributeDefinitions": schema["attribute_definitions"],
                                 "GlobalSecondaryIndexUpdates": [{"Create": g}]}, endpoint)
            steps.append("update add index %s" % g["IndexName"])
            settle(name, endpoint)
    if bool(cur.get("DeletionProtectionEnabled", False)) != schema["deletion_protection"]:
        call("UpdateTable", {"TableName": name, "DeletionProtectionEnabled": schema["deletion_protection"]}, endpoint)
        steps.append("update deletion protection %s" % schema["deletion_protection"])
    ttl = schema["ttl"]
    got = call("DescribeTimeToLive", {"TableName": name}, endpoint).get("TimeToLiveDescription", {})
    if got.get("TimeToLiveStatus") not in ("ENABLED", "ENABLING") or got.get("AttributeName") != ttl["attribute"]:
        call("UpdateTimeToLive", {"TableName": name, "TimeToLiveSpecification": {"Enabled": ttl["enabled"], "AttributeName": ttl["attribute"]}}, endpoint)
        steps.append("update ttl %s" % ttl["attribute"])
    try:
        pitr = call("DescribeContinuousBackups", {"TableName": name}, endpoint)["ContinuousBackupsDescription"]
        status = pitr.get("PointInTimeRecoveryDescription", {}).get("PointInTimeRecoveryStatus")
        if (status == "ENABLED") != schema["point_in_time_recovery"]:
            call("UpdateContinuousBackups", {"TableName": name, "PointInTimeRecoverySpecification": {"PointInTimeRecoveryEnabled": schema["point_in_time_recovery"]}}, endpoint)
            steps.append("update point-in-time recovery %s" % schema["point_in_time_recovery"])
    except DdbError as e:
        if e.code != "UnknownOperationException":
            raise   # only "the emulator does not implement it" is ignorable; AccessDenied, Validation, throttling are real
        steps.append("emulator-ignored point-in-time recovery (%s)" % e.code)
    return steps


def main(argv):
    endpoint = None
    schema_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "schemas", "orders.table.json")
    i = 1
    while i < len(argv):
        if argv[i] == "--endpoint" and i + 1 < len(argv):
            endpoint = argv[i + 1]; i += 2
        elif argv[i] == "--schema" and i + 1 < len(argv):
            schema_path = argv[i + 1]; i += 2
        else:
            print("usage: apply_tables.py [--endpoint URL] [--schema FILE]", file=sys.stderr); return 2
    steps = apply(load(schema_path), endpoint)
    for s in steps or ["unchanged"]:
        print(s)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
