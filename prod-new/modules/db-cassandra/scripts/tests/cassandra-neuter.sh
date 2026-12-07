#!/usr/bin/env bash
# cassandra-neuter.sh - proves every rule of scripts/cassandra-check.sh is KILLED when neutered: for each rule it makes a scratch copy of the
# module, turns the rule's `fail("RULE", ...)` calls into no-ops, runs ONLY that rule's mutations of the selftest against the neutered check
# and requires the selftest to go RED (the rule's mutations stay green -> a failing selftest). The control (unneutered) must pass.
# Every rule, MISSING and TABLE included, is neutered. Prints `rules N, each killed: K`; exit 1 unless K == N. Hermetic (no docker); about 30 s.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); MOD=$(cd "$HERE/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-neuter.XXXXXX"); trap 'rm -rf "$T"' EXIT
RULES=$(grep -oE 'fail\("[A-Z-]+"' "$MOD/scripts/cassandra-check.sh" | sed 's/fail("//; s/"//' | sort -u || true)
total=0; killed=0
for r in $RULES; do
  total=$((total+1)); d=$T/$r; mkdir -p "$d"; cp -R "$MOD/." "$d/"
  before=$(cksum < "$d/scripts/cassandra-check.sh")
  sed -i.bak "s/fail(\"$r\", /_noop(\"$r\", /g; s/fail(rule, \(.*\))$/fail(rule, \1)/" "$d/scripts/cassandra-check.sh"; rm -f "$d/scripts/cassandra-check.sh.bak"
  # rules that fail through a variable rule name (ylo) keep working for the others; the no-op must exist
  sed -i.bak 's/^    def fail(rule, msg):/    def _noop(rule, msg): pass\n    def fail(rule, msg):/' "$d/scripts/cassandra-check.sh"; rm -f "$d/scripts/cassandra-check.sh.bak"
  [ "$before" != "$(cksum < "$d/scripts/cassandra-check.sh")" ] || { echo "NOT NEUTERED $r"; continue; }
  ONLY_RULE=$r bash "$MOD/scripts/tests/cassandra-selftest.sh" >/dev/null 2>&1; ctl=$?
  ONLY_RULE=$r bash "$d/scripts/tests/cassandra-selftest.sh" >"$T/$r.out" 2>&1; rc=$?
  if [ "$ctl" = 0 ] && [ "$rc" != 0 ]; then killed=$((killed+1)); echo "killed $r ($(tail -1 "$T/$r.out"))"; else echo "SURVIVED $r (control rc $ctl, neutered rc $rc)"; fi
  rm -rf "$d"
done
echo "rules $total, each killed: $killed"
[ "$total" -gt 0 ] && [ "$killed" = "$total" ]
