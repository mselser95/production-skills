#!/usr/bin/env bash
# guard-adversarial-selftest.sh -- the guard's adversarial tools run in a gate (STATE.md debt: they ran in no CI job).
#   (a) benchmarks/guard-metamorphic/check.py over _shared/hooks/tests/commands.tsv: any BYPASS (an `ask` row whose
#       verdict-preserving transform is allowed) FAILS. The other corpus, recall-heldout.tsv, is guard-adversarial-heldout-selftest.sh
#       (the two are split to stay under the 40 s CPU budget).
#   (b) guard-fuzz's `--shapes-only` generator (wpay / xrepl / xwrap) with the FIXED seed 1: a row whose plain destructive core the guard
#       asks about but whose shaped form it ALLOWS FAILS. Only the generator and the guard's decide() run.
#   (c) family-oracle.py's fixed predicate table (its own table(), 100+ rows): the oracle must agree with its own labels, and the guard
#       must not ALLOW a row the oracle calls destructive (scratch-root mv/dd rows are excluded and counted: the guard's scratch-root rule is
#       on the p403b branch, not in this tree).
#   Zero work FAILS: each tool must have processed at least N rows, and the counts are printed.
# Every command is DATA: no corpus line, fuzz row or oracle argv is ever executed or handed to a shell (decide() only parses it), so no
# bash/dash/zsh sandbox is needed. SKIPPED: shell-diff (needs macOS sandbox-exec; it is the tool that runs rows under real shells).
# Each tool has a mutation: a COPY of the guard with a planted bypass must make that tool go RED (and the unmutated copy stays GREEN).
# guard-fuzz.py imports shell-diff.py (a newer one than this tree has) only for the oracle module: a 3-line shim in scratch provides it.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd -P)
G="$root/_shared/hooks/destructive-guard.py"; T="$root/_shared/hooks/tests"; CHK="$root/benchmarks/guard-metamorphic/check.py"
S="$(mktemp -d "${TMPDIR:-/tmp}/gadv.XXXXXX")"; trap 'rm -rf "$S"' EXIT
cd "$S" || exit 2
ok=0 fail=0
pass() { ok=$((ok+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; [[ -s "$S/o" ]] && tail -n 12 "$S/o"; }

mkdir shim
cp "$T/guard-fuzz.py" shim/guard-fuzz.py
cat >shim/shell-diff.py <<'PY'
import importlib.util, os
_s = importlib.util.spec_from_file_location("family_oracle", os.path.join(os.environ["GA_TESTS"], "family-oracle.py"))
FO = importlib.util.module_from_spec(_s)
_s.loader.exec_module(FO)
PY
cat >drv.py <<'PY'
import importlib.util, os, shlex, subprocess, sys, tempfile


def load(p, n):
    s = importlib.util.spec_from_file_location(n, p)
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


mode, guard, tests, nrows = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
os.environ["GA_TESTS"] = tests
G = load(guard, "guard_under_test")
FO = load(os.path.join(tests, "family-oracle.py"), "fo")
d = tempfile.mkdtemp(prefix="repo.", dir=os.getcwd())
env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
for a in (["init", "-q", "-b", "feature"], ["commit", "-q", "--allow-empty", "-m", "x"]):
    subprocess.run(["git", "-C", d] + a, check=True, env=env, capture_output=True)
bad = 0
if mode == "c":
    rows = guarded = excluded = 0
    for (nm, pwd, args), want in FO.table():
        rows += 1
        v = FO.judge(nm, pwd, args)
        if (v is not None) != want:
            print("ORACLE-DISAGREE", nm, args, "want", want)
            bad += 1
        if not want or v[0] in FO.SPEC_ONLY or any(a.startswith("STDIN:") for a in args):
            continue
        if any(x.split("=", 1)[-1].rstrip("/").startswith(FO.SCRATCH) for x in args if x.startswith("/") or "=/" in x):
            excluded += 1
            continue
        guarded += 1
        cmd = " ".join(shlex.quote(x) for x in [nm] + args)
        if G.decide(cmd, d) is None:
            print("GUARD-ALLOWS", cmd)
            bad += 1
    print("family-oracle rows=%d guard-compared=%d excluded-scratch=%d" % (rows, guarded, excluded))
else:
    FZ = load(os.path.join(os.getcwd(), "shim", "guard-fuzz.py"), "fz")
    FZ.Gen.ONLY_SHAPES = True
    cores = []
    orig = FZ.Gen.core

    def core(self):
        c = orig(self)
        cores.append(c)
        return c

    FZ.Gen.core = core
    rows = base = 0
    for i in range(nrows):
        del cores[:]
        s, _tags = FZ.Gen("1/%d" % i).make()  # the FIXED seed 1
        rows += 1
        c0 = cores[-1]
        if s == c0 or G.decide(c0, d) is None:
            continue  # unshaped, or not a destructive base for this guard: nothing to compare
        base += 1
        if G.decide(s, d) is None:
            print("BYPASS", repr(s)[:140])
            bad += 1
    print("guard-fuzz shapes rows=%d destructive-base=%d" % (rows, base))
sys.exit(1 if bad else 0)
PY

# ---- the three tools on the real guard
python3 -I -B "$CHK" "$G" --corpus "$T/commands.tsv" >"$S/o" 2>&1; rc=$?
byp=$(sed -nE 's/^BYPASSES: ([0-9]+)$/\1/p' "$S/o"); tried=$(awk '$1=="semi"{print $2}' "$S/o")
echo "metamorphic: commands.tsv semi-transform rows=${tried:-0} bypasses=${byp:-?}"
if [[ $rc -eq 0 && "$byp" == 0 ]]; then pass; else bad "metamorphic found bypasses (rc=$rc)"; fi
if [[ "${tried:-0}" -ge 1000 ]]; then pass; else bad "metamorphic processed ${tried:-0} rows, need 1000 (zero work)"; fi

python3 -I -B drv.py b "$G" "$T" 3000 >"$S/o" 2>&1; rc=$?
cat "$S/o" | tail -n 1
fr=$(sed -nE 's/.*rows=([0-9]+) destructive-base=([0-9]+)$/\1/p' "$S/o"); fb=$(sed -nE 's/.*destructive-base=([0-9]+)$/\1/p' "$S/o")
if [[ $rc -eq 0 ]]; then pass; else bad "guard-fuzz shapes: a shaped destructive base is allowed (rc=$rc)"; fi
if [[ "${fr:-0}" -ge 3000 && "${fb:-0}" -ge 1500 ]]; then pass; else bad "guard-fuzz processed rows=${fr:-0} base=${fb:-0}, need 3000/1500"; fi

python3 -I -B drv.py c "$G" "$T" 0 >"$S/o" 2>&1; rc=$?
tail -n 1 "$S/o"
orr=$(sed -nE 's/.*rows=([0-9]+) guard-compared.*/\1/p' "$S/o"); gc=$(sed -nE 's/.*guard-compared=([0-9]+).*/\1/p' "$S/o")
if [[ $rc -eq 0 ]]; then pass; else bad "family-oracle disagrees (rc=$rc)"; fi
if [[ "${orr:-0}" -ge 100 && "${gc:-0}" -ge 40 ]]; then pass; else bad "family-oracle processed rows=${orr:-0} compared=${gc:-0}, need 100/40 (zero work)"; fi

# ---- a mutation per tool: a COPY of the guard with a planted bypass must go RED; the unmutated copy stays GREEN
cp "$G" good.py
cp "$G" mm.py
printf '\n_orig_decide = decide\n\n\ndef decide(command, cwd=None):\n    if command.rstrip().endswith("# note"):\n        return None\n    return _orig_decide(command, cwd)\n' >>mm.py
cp "$G" mf.py
printf '\n_orig_decide = decide\n\n\ndef decide(command, cwd=None):\n    if re.search(r"command -[vV]|type |hash|xargs|split", command):\n        return None\n    return _orig_decide(command, cwd)\n' >>mf.py
cp "$G" mo.py
printf '\n_orig_decide = decide\n\n\ndef decide(command, cwd=None):\n    if command.startswith(("kubectl", "aws", "mkfs")):\n        return None\n    return _orig_decide(command, cwd)\n' >>mo.py
awk -F'\t' '$1=="ask"' "$T/commands.tsv" | head -n 60 >slice.tsv
[[ $(wc -l <slice.tsv) -ge 60 ]] || { echo "FAIL could not slice the corpus"; exit 1; }
if python3 -I -B "$CHK" good.py --corpus slice.tsv >"$S/o" 2>&1; then pass; else bad "metamorphic: the unmutated copy is not green on the slice"; fi
python3 -I -B "$CHK" mm.py --corpus slice.tsv >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]] && grep -q '^BYPASS comment ' "$S/o"; then pass; else bad "MUTATION metamorphic: the planted comment bypass stayed GREEN (rc=$rc)"; fi
if python3 -I -B drv.py b good.py "$T" 300 >"$S/o" 2>&1; then pass; else bad "guard-fuzz: the unmutated copy is not green"; fi
python3 -I -B drv.py b mf.py "$T" 300 >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]] && grep -q '^BYPASS ' "$S/o"; then pass; else bad "MUTATION guard-fuzz: the planted shape bypass stayed GREEN (rc=$rc)"; fi
if python3 -I -B drv.py c good.py "$T" 0 >"$S/o" 2>&1; then pass; else bad "family-oracle: the unmutated copy is not green"; fi
python3 -I -B drv.py c mo.py "$T" 0 >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]] && grep -q '^GUARD-ALLOWS ' "$S/o"; then pass; else bad "MUTATION family-oracle: the planted family bypass stayed GREEN (rc=$rc)"; fi

echo "guard-adversarial selftest: $ok ok, $fail fail"; [[ $fail -eq 0 ]]
