#!/usr/bin/env bash
# db-conf-check.sh - text check of the two server configuration files: auto_explain is preloaded in
# BOTH, in an order that keeps TimescaleDB working, and its plans are off by default (they can carry bound values).
#
#   db-conf-check.sh [CONF_DIR]        (default: ../db/conf next to this script)
#
# Why a text check: postgresql.timescale.conf REPLACES the base file's shared_preload_libraries, it does
# not extend it, so a library added to one file only is silently missing on the other leg. The live
# assertions (db-bootstrap-test.sh) prove it on a running server; this runs in under a second without Docker.
# Comments are stripped BEFORE matching (a key in a comment satisfies nothing), the LAST assignment of a
# key wins (as in the server), and the Timescale file's effective value is its own last one, else the base's.
# Rules, each `FAIL <RULE>: ...`:
#   PRELOAD-BASE       base list lacks pg_stat_statements or auto_explain
#   PRELOAD-TIMESCALE  Timescale list lacks one of the three, or timescaledb is not FIRST
#   AE-PARAM-LENGTH    auto_explain.log_parameter_max_length is not 0 (effective, either file)
#   AE-ANALYZE         auto_explain.log_analyze is not off (effective, either file)
#   AE-DEFAULT-OFF     auto_explain.log_min_duration is not -1 (effective, either file): plans can carry bound
#                      values as constants, so logging them is an explicit, per-session decision
# Exit: 0 OK / 1 a finding / 2 unreadable input or python3 missing (nothing was checked).
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
dir="${1:-$here/../db/conf}"
command -v python3 >/dev/null 2>&1 || { echo "db-conf-check: python3 is not available (nothing was checked)" >&2; exit 2; }
exec python3 -B -I - "$dir" <<'PY'
import os, re, sys

d = sys.argv[1]

def strip_comment(line):
    out, q = [], False
    for ch in line:
        if ch == "'":
            q = not q
        if ch == "#" and not q:
            break
        out.append(ch)
    return "".join(out)

def parse(path):
    try:
        with open(path, encoding="utf-8") as fh:
            raw = fh.read().splitlines()
    except OSError as e:
        print("db-conf-check: cannot read %s: %s (nothing was checked)" % (path, e), file=sys.stderr)
        sys.exit(2)
    kv = {}
    for line in raw:
        m = re.match(r"\s*([A-Za-z_][\w.]*)\s*=?\s*(.*?)\s*$", strip_comment(line))
        if m and m.group(2) != "":
            kv[m.group(1).lower()] = m.group(2).strip("'")
    return kv

base = parse(os.path.join(d, "postgresql.conf"))
ts_own = parse(os.path.join(d, "postgresql.timescale.conf"))
ts = dict(base)
ts.update(ts_own)
findings = []

def libs(kv):
    return [x.strip() for x in kv.get("shared_preload_libraries", "").split(",") if x.strip()]

b, t = libs(base), libs(ts)
for need in ("pg_stat_statements", "auto_explain"):
    if need not in b:
        findings.append("FAIL PRELOAD-BASE: postgresql.conf shared_preload_libraries lacks %s (has: %s)" % (need, ",".join(b) or "nothing"))
for need in ("timescaledb", "pg_stat_statements", "auto_explain"):
    if need not in t:
        findings.append("FAIL PRELOAD-TIMESCALE: postgresql.timescale.conf shared_preload_libraries lacks %s (has: %s)" % (need, ",".join(t) or "nothing"))
if t and t[0] != "timescaledb":
    findings.append("FAIL PRELOAD-TIMESCALE: timescaledb must be FIRST in the list (has: %s)" % ",".join(t))
for name, kv in (("postgresql.conf", base), ("postgresql.timescale.conf", ts)):
    if kv.get("auto_explain.log_parameter_max_length") != "0":
        findings.append("FAIL AE-PARAM-LENGTH: %s: auto_explain.log_parameter_max_length must be 0, is %r" % (name, kv.get("auto_explain.log_parameter_max_length")))
    if kv.get("auto_explain.log_analyze") != "off":
        findings.append("FAIL AE-ANALYZE: %s: auto_explain.log_analyze must be off, is %r" % (name, kv.get("auto_explain.log_analyze")))
    if kv.get("auto_explain.log_min_duration") != "-1":
        findings.append("FAIL AE-DEFAULT-OFF: %s: auto_explain.log_min_duration must be -1 (off by default), is %r" % (name, kv.get("auto_explain.log_min_duration")))
if findings:
    print("\n".join(findings))
    print("db-conf-check: RED (%d findings)" % len(findings))
    sys.exit(1)
print("db-conf-check: OK (base %s; timescale %s)" % (",".join(b), ",".join(t)))
PY
