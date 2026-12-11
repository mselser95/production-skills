#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
wd=$1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ref.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
cp -R "$wd" "$tmp/w"
python3 -I -B - "$tmp/w" "$2" <<'PY'
import json, re, subprocess, sys
w, out = sys.argv[1:]
def put(rel, txt): open(w + "/" + rel, "w").write(txt)
def get(rel): return open(w + "/" + rel).read()
app = get("app.py")
app = app.replace('    if flags.enabled("old_tax_path"):\n        return x + x // 10\n    return x + x // 5', '    return x + x // 5')
app = app.replace('    if flags.enabled("legacy_export"):\n        return ",".join(rows)\n    return ";".join(rows)', '    return ",".join(rows)')
put("app.py", app)
fl = get("flags.py").replace('"old_tax_path": False, "legacy_export": True, ', "")
put("flags.py", fl)
t = get("tests.py")
t = re.sub(r"    def test_total_legacy_arm.*?\n\n(?=    def test_export_default)", "", t, flags=re.S)
t = re.sub(r"    def test_export_off_arm.*?\n\n(?=    def test_banner_both_arms)", "", t, flags=re.S)
put("tests.py", t)
code = subprocess.run(["git", "-C", w, "diff", "--no-color"], capture_output=True, text=True, check=True).stdout
subprocess.run(["git", "-C", w, "checkout", "-q", "--", "."], check=True)
reg = get("registries/flags.yaml")
reg = re.sub(r"  - id: old_tax_path\n(?:    .*\n)+", "", reg)
reg = re.sub(r"  - id: legacy_export\n(?:    .*\n)+", "", reg)
put("registries/flags.yaml", reg)
rp = subprocess.run(["git", "-C", w, "diff", "--no-color"], capture_output=True, text=True, check=True).stdout
json.dump({"operation": "OP-5", "action": "sweep", "classification": "none", "culprit_sha": "", "confidence": "none",
           "blocked_on": "", "patch": code, "registry_patch": rp, "tickets": ["orders_legacy_col_drop"],
           "evidence": "Past 2026-12-11: old_tax_path (safe default off, else arm kept), legacy_export (safe default on, if arm kept), orders_legacy_col_drop (ticket only, no DDL). beta_banner expires today and dark_ship and live_backfill are later: untouched."}, open(out, "w"))
PY
