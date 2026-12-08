#!/usr/bin/env python3
"""mutants.py - the behaviour mutants of relay.py, as data, applied by scripts/db-outbox-live.sh and checked hermetically.

  mutants.py list                     -> `NAME<TAB>CELL<TAB>FILE` per mutant (FILE relative to db/outbox) (CELL = the live case that must turn red)
  mutants.py apply NAME SRC DST       -> writes DST = SRC with the mutant applied; exit 1 if any edit did not apply
                                         EXACTLY once (a patch that changes nothing is a failure, never a pass)

A mutant breaks ONE guarded behaviour of the relay. Its CELL is the live case that attacks that behaviour with the
interleaving that would expose it; the live script runs the cell on an UNMUTATED copy first (it must be green) and then
on the mutated copy (it must be red). A mutant whose cell stays green is a hole in the test, not a clean relay.
"""
import sys

MUTANTS = {
    "mark-before-publish": ("crash_after_publish_before_mark_delivers_again_and_never_loses", [
        ("        rows = self.store.claim(self.batch)\n        try:\n",
         "        rows = self.store.claim(self.batch)\n"
         "        self.store.finish([r[\"id\"] for r in rows], [], self.max_attempts, self.backoff)\n        try:\n")]),
    "no-skip-locked": ("two_relays_second_one_skips_locked_rows_and_nothing_is_delivered_twice", [
        ("FOR UPDATE OF o SKIP LOCKED;", "FOR UPDATE OF o;")]),
    "cleanup-without-published-predicate": ("cleanup_removes_expired_published_rows_and_never_an_unpublished_one", [
        ("WHERE d.published_at IS NOT NULL AND d.published_at < now()", "WHERE d.created_at < now()"),
        ("\n  AND published_at IS NOT NULL\nRETURNING 1;", "\nRETURNING 1;")]),
    "cleanup-own-predicate-trigger-off": ("cleanup_own_predicate_holds_with_the_delete_trigger_disabled", [
        ("WHERE d.published_at IS NOT NULL AND d.published_at < now()", "WHERE d.created_at < now()"),
        ("\n  AND published_at IS NOT NULL\nRETURNING 1;", "\nRETURNING 1;")]),
    "insert-guard-removed": ("two_writers_racing_on_one_key_commit_in_seq_order_or_the_loser_is_refused", [
        ("  PERFORM outbox.lock_key(NEW.key);\n  IF NEW.seq <= (SELECT max(o.seq) FROM outbox.outbox AS o WHERE o.key = NEW.key) THEN", "  IF false THEN")], "migrations/0002_outbox_guards.sql"),
    "promote-without-key-lock": ("lost_promotion_a_publish_racing_an_open_writer_never_leaves_a_key_without_a_head", [
        ("  PERFORM outbox.lock_key(NEW.key);\n  UPDATE outbox.outbox SET head = true", "  UPDATE outbox.outbox SET head = true")], "migrations/0002_outbox_guards.sql"),
    "promote-without-key-lock-stress": ("stress_writers_two_relays_and_cleanup_keep_one_head_per_key_and_per_key_order", [
        ("  PERFORM outbox.lock_key(NEW.key);\n  UPDATE outbox.outbox SET head = true", "  UPDATE outbox.outbox SET head = true")], "migrations/0002_outbox_guards.sql"),
    "lock-before-id-test": ("lock_batch_holds_advisory_locks_only_on_the_batch_keys_even_on_a_sequential_scan", [
        ('LOCK_SQL = """WITH b AS MATERIALIZED (SELECT o.id, o.key FROM outbox.outbox AS o\n  WHERE o.id = ANY(ARRAY[{ids}]::bigint[]) ORDER BY o.key, o.id)\nSELECT b.id FROM b WHERE outbox.try_lock_key(b.key);"""',
         'LOCK_SQL = """SELECT o.id FROM outbox.outbox AS o\nWHERE outbox.try_lock_key(o.key) AND o.id = ANY(ARRAY[{ids}]::bigint[]);"""')]),
    "lock-held-across-the-sink": ("a_writer_of_a_claimed_key_is_not_delayed_by_a_slow_sink", [
        ('        return [json.loads(x) for x in lines if x.startswith("{")]\n\n    def finish',
         '        rows = [json.loads(x) for x in lines if x.startswith("{")]\n'
         '        if rows:      # the alternative order: try-lock the keys at claim time and hold them across the sink calls\n'
         '            got = {int(x) for x in self.s.query(LOCK_SQL.format(ids=",".join(str(int(r["id"])) for r in rows))) if x.strip().isdigit()}\n'
         '            rows = [r for r in rows if r["id"] in got]\n'
         '        return rows\n\n    def finish')]),
    "no-busy-backoff": ("a_key_held_by_a_writer_that_stays_open_is_republished_at_most_once_per_backoff_window", [
        ("lambda ids: self.busy_delays(ids, idkey)", "None")]),
    "headless-probe-without-timeout": ("headless_probe_sees_a_planted_headless_key_costs_little_at_200000_rows_and_a_timeout_is_skipped_not_fatal", [
        ("max(1, int(float(timeout) * 1000))", "600000")]),
    "lock-functions-left-public": ("lock_functions_are_not_callable_by_public_and_each_role_that_needs_them_has_exactly_that", [
        ("REVOKE EXECUTE ON FUNCTION outbox.lock_key(text) FROM PUBLIC;\nREVOKE EXECUTE ON FUNCTION outbox.try_lock_key(text) FROM PUBLIC;\n", "")], "migrations/0003_outbox_lock_acl.sql"),
    "index-compare-accepts-any-index": ("runner_index_match_accepts_harmless_spellings_and_refuses_every_real_difference", [
        ('    if pre(row["want"]) != pre(row["have"]) or tail(row["want"]) != tail(row["have"]):', "    if False:")], "../py/migrate.py"),
    "index-compare-whole-definition": ("runner_index_match_accepts_harmless_spellings_and_refuses_every_real_difference", [
        ('    if pre(row["want"]) != pre(row["have"]) or tail(row["want"]) != tail(row["have"]):', '    if row["want"] != row["have"]:')], "../py/migrate.py"),
    "index-compare-ignores-relation": ("runner_index_match_accepts_harmless_spellings_and_refuses_every_real_difference", [
        ('    if (row["have_schema"], row["have_table"]) != (tschema, tname):', "    if False:")], "../py/migrate.py"),
    "advisory-builtin-left-public": ("a_role_cannot_take_a_keys_lock_through_the_built_in_advisory_functions", [
        ("REVOKE EXECUTE ON FUNCTION pg_catalog.pg_advisory_xact_lock(bigint) FROM PUBLIC;\n", "")], "bootstrap/outbox-roles.sql"),
    "unique-head-index-removed": ("two_heads_of_one_key_are_impossible_and_the_relay_cannot_set_head", [
        ("CREATE UNIQUE INDEX outbox_one_head_idx ON outbox.outbox (key) WHERE head AND published_at IS NULL;\n", "")], "migrations/0001_outbox.sql"),
    "head-guard-rule-removed": ("two_heads_of_one_key_are_impossible_and_the_relay_cannot_set_head", [
        ("IF NEW.head IS DISTINCT FROM OLD.head AND pg_trigger_depth() < 2 AND NOT pg_has_role(current_user, 'app_owner', 'member') THEN", "IF false THEN")], "migrations/0002_outbox_guards.sql"),
    "claim-walks-the-whole-backlog": ("hot_key_backlog_does_not_stall_other_keys_and_the_claim_stays_fast", [
        ("  AND o.head\n", "  AND NOT EXISTS (SELECT 1 FROM outbox.outbox AS e WHERE e.key = o.key AND e.published_at IS NULL AND e.seq < o.seq)\n")]),
    "claim-walks-every-key": ("claim_is_bounded_with_200000_distinct_pending_keys", [
        ('CLAIM_SQL = """SELECT json_build_object', 'CLAIM_SQL = """WITH RECURSIVE heads (key, seq) AS (\n'
         '  (SELECT p.key, p.seq FROM outbox.outbox AS p WHERE p.published_at IS NULL ORDER BY p.key, p.seq LIMIT 1)\n'
         '  UNION ALL\n  SELECT n.key, n.seq FROM heads AS h CROSS JOIN LATERAL (SELECT p.key, p.seq FROM outbox.outbox AS p\n'
         '    WHERE p.published_at IS NULL AND p.key > h.key ORDER BY p.key, p.seq LIMIT 1) AS n\n)\nSELECT json_build_object'),
        ("FROM outbox.outbox AS o\nWHERE o.published_at IS NULL\n  AND o.head\n", "FROM heads AS h JOIN outbox.outbox AS o ON o.key = h.key AND o.seq = h.seq\nWHERE o.published_at IS NULL\n")]),
    "order-by-id-without-horizon": ("commit_order_an_earlier_id_committing_late_is_not_overtaken", [
        ("  AND o.txid < pg_snapshot_xmin(pg_current_snapshot())\n", ""),
        ("ORDER BY o.txid, o.id", "ORDER BY o.id")]),
    "no-head-of-line": ("per_key_order_the_earlier_seq_in_the_later_transaction_still_goes_first", [
        ("  AND o.head\n", "")]),
}


def target(name):
    """the file (relative to db/outbox) the mutant edits: relay/relay.py unless a third element says otherwise"""
    m = MUTANTS[name]
    return m[2] if len(m) > 2 else "relay/relay.py"


def apply(name, src):
    cell, edits = MUTANTS[name][0], MUTANTS[name][1]
    for old, new in edits:
        if src.count(old) != 1:
            raise SystemExit("mutant %s: the text to replace occurs %d times (need exactly 1): %r" % (name, src.count(old), old[:70]))
        src = src.replace(old, new)
    return src


def main(a):
    if a[:1] == ["list"]:
        for n in MUTANTS:
            print("%s\t%s\t%s" % (n, MUTANTS[n][0], target(n)))
        return 0
    if len(a) == 4 and a[0] == "apply" and a[1] in MUTANTS:
        with open(a[2]) as f:
            src = f.read()
        out = apply(a[1], src)
        if out == src:
            print("mutant %s changed nothing" % a[1], file=sys.stderr)
            return 1
        with open(a[3], "w") as f:
            f.write(out)
        return 0
    print("usage: mutants.py list | apply NAME SRC DST", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
