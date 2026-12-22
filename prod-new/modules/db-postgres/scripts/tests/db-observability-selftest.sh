#!/usr/bin/env bash
# db-observability-selftest.sh - hermetic selftest of the database's monitoring bundle.
# NO Docker, no network: scripts/db-scrape-test.sh runs against a fake `docker` first on
# PATH that records every call and serves canned scrape text and a canned `docker inspect`.
# Covers:
#   1. parity-check.sh on the real tree, and one breaking case per rule. The cases run
#      IN ONE PROCESS (a python harness executes parity's own code against in-memory copies
#      of the tree: no fork per case); three runs go through the real shell wrapper;
#   2. the exporter overlay's static rules and the exporter ALLOWLIST (flags, variable
#      names, entrypoint, mounts), one breaking case each;
#   3. `promtool test rules` on the alert tests IF promtool is on PATH (else SKIP);
#   4. db-scrape-test.sh: clean, pg_up 0, a missing metric, a failing collector, a
#      published port, an elevated role, a write that works, a downgraded exporter
#      (flags, variables, mounts, entrypoint), teardown of exactly its own project,
#      --mutate revoke-monitor (RED, and a survivor), a hung docker. Scenarios that differ in
#      one fake response share ONE run (runs are cached by script + environment + arguments);
#   5. the `db-test` recipe in the repo Makefile runs the checks in the pinned order;
#   6. mutations of the checks themselves, on scratch copies. EVERY mutant is PAIRED: before
#      it is judged, the same scenario runs against an UNMUTATED copy placed the same way and
#      must be green (else `FAIL mutant NAME: its control is not green`, the suite is red),
#      its patch must change the file, and it must go RED. A meta-case proves a vacuous
#      setup is reported as such.
#   7. the independent cases (the paired mutants, the backup and CI-wiring cases, the parity harness, the
#      real-tree wrapper runs, the hung-docker cases) run as concurrent jobs (`defer`, `flush_jobs`; width
#      SELFTEST_JOBS, default 4); each job reports its own tally and the output is replayed in order; a job
#      that leaves no result FAILS the suite.
# Final line: `N ok, M failed[, K skipped]`. Exit 1 if any failed.
# Needs python3 + PyYAML (the same dependency as parity-check.sh); without it the run
# FAILS, it does not skip.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
scripts="$(cd "$here/.." && pwd)"
dbdir="$(cd "$here/../../db" && pwd)"
obs="$dbdir/observability"
scrape="$scripts/db-scrape-test.sh"
parity="$obs/parity-check.sh"
makefile="$scripts/../../../../Makefile"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/dbobs-selftest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
# an interrupt or a TERM stops the jobs it started (they would outlive the scratch dir), then leaves with the usual 128+signal status
JPIDS=()
trap 'kill ${JPIDS[@]+"${JPIDS[@]}"} 2>/dev/null; exit 130' INT
trap 'kill ${JPIDS[@]+"${JPIDS[@]}"} 2>/dev/null; exit 143' TERM
ok=0; bad=0; skipped=0
export TMPDIR="$tmp"   # the scrape test's scratch dir lands here, never in the real /tmp
mkdir -p "$tmp/mut" "$tmp/runs" "$tmp/bin" "$tmp/empty"
# the suite must leave the module's real tree exactly as it found it: its status (tracked changes,
# untracked and ignored files) is read now and compared at the end (skipped outside a git checkout)
modroot="$(cd "$here/../.." && pwd)"
tree_status() { git -C "$modroot" status --porcelain --ignored -- . 2>/dev/null; }
tree0=""; tree_git=0
if git -C "$modroot" rev-parse --is-inside-work-tree >/dev/null 2>&1; then tree_git=1; tree0="$(tree_status)"; fi

if ! python3 -B -c 'import yaml' 2>/dev/null; then
  echo "FAIL prerequisite: python3 with PyYAML is required (pip install PyYAML)"
  echo "0 ok, 1 failed"; exit 1
fi

# per-section wall time (whole seconds), printed as a table before the final line
TN=(); TT=(); SECT_NAME=""; SECT_T0=$SECONDS
sect() { local now=$SECONDS; [[ -z $SECT_NAME ]] || { TN+=("$SECT_NAME"); TT+=("$((now - SECT_T0))"); }; SECT_NAME="${1:-}"; SECT_T0=$now; }
pass() { echo "ok   $1"; ok=$((ok + 1)); }
flunk() { echo "FAIL $1${2:+ ($2)}"; bad=$((bad + 1)); }
# sdebug WHAT: with SELFTEST_DEBUG=1, the last scenario's exit status and output tail (why a case failed)
sdebug() {
  [[ -z ${SELFTEST_DEBUG:-} ]] || { echo "  debug ($1): rc=${rc:-?}"; printf '%s\n' "${out:-}" | tail -n 12 | sed 's/^/  | /'; }
}
expect_ok() { # name fn args...: the case must pass
  local name="$1"; shift
  if "$@"; then pass "$name"
  else
    flunk "$name"
    sdebug "$name"
  fi
}
# tmo SECS cmd...: a hard wall-clock limit (no GNU timeout on a stock macOS)
tmo() {
  local s="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$s" "$@"
  elif command -v perl >/dev/null 2>&1; then perl -e 'alarm shift; exec @ARGV' "$s" "$@"
  else "$@"; fi
}
# replace_in FILE OLD NEW: literal, every occurrence; fails when OLD is absent or the patch
# would change nothing
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
replace_in() {
  # python3 (a hard prerequisite of this suite) on BYTES: every ${t#*"$a"} / ${t%%"$a"*} cut costs seconds per call on
  # a file-sized text under bash 3.2 (13 s on parity-check.sh, 67 KB; the cost grows with the text, not the pattern)
  python3 -B -I -c '
import os, sys
f, old, new = (os.fsencode(a) for a in sys.argv[1:4])
body = open(f, "rb").read()
if old not in body:
    sys.stderr.write("selftest: anchor not found in %s: %s\n" % (os.fsdecode(f), os.fsdecode(old))); sys.exit(1)
if old == new:
    sys.stderr.write("selftest: the patch is a no-op in %s: %s\n" % (os.fsdecode(f), os.fsdecode(old))); sys.exit(1)
if old: open(f, "wb").write(body.replace(old, new))
' "$1" "$2" "$3"
}

# ---- deferred jobs: independent cases run concurrently, each in its own subshell --------------------
# `defer CMD ARGS...` queues one case; `flush_jobs` runs the queue ONCE, at the end, in a bounded pool
# (SELFTEST_JOBS, default 4; a token FIFO, so no `wait -n` and bash 3.2 works), then replays each job's
# output IN QUEUE ORDER and adds its tally to the counters here. A subshell never touches the parent's
# counters: a job counts into its own ok/bad/skipped and writes them to <n>.res as its LAST act. A job
# with no (or a malformed) .res FAILS the suite loudly; it is never an under-count. Every job owns its
# files (bk_n / insn offsets, per-process log names), nothing is shared between concurrent cases.
JD="$tmp/jobs"; mkdir -p "$JD"
JC=(); JSLOW=(); ITK=(); ITV=(); JI=0; DEFER_SLOW=0; JOBTAG=p   # JOBTAG: the job number inside a job (names its own run logs and canned files)
# a SLOW job (DEFER_SLOW=1: a long wait or a long single process) starts at once, outside the pool, so its
# wait overlaps the rest of the run; every other job starts from run_pool.
# A slow job forks at QUEUE time (it sees the state of that moment); a pool job forks at FLUSH time: its arguments were captured by value
# when it was queued, but globals and fixtures are read late, so a deferred case must not depend on state a later line changes.
jadd() {
  local c; printf -v c '%q ' "$@"; JC+=("$c"); JI=$((${#JC[@]} - 1))
  if [[ $DEFER_SLOW == 1 ]]; then JSLOW+=(started); ( ( job_body "$JI" ) ) & JPIDS+=("$!"); else JSLOW+=(pool); fi
}
defer() { jadd "$@"; ITK+=(blk); ITV+=("$JI"); }
job_body() { # IDX: runs in a subshell
  local i="$1"
  ok=0; bad=0; skipped=0; JOBTAG="j$i"; bk_n=$((i * 10)); insn=$((1000 * (i + 1)))
  eval "${JC[i]}" > "$JD/$i.out" 2>&1
  printf '%s %s %s\n' "$ok" "$bad" "$skipped" > "$JD/$i.tmp" && mv "$JD/$i.tmp" "$JD/$i.res"
}
run_pool() {
  local fifo="$JD/tok" width="${SELFTEST_JOBS:-4}" i k
  mkfifo "$fifo" && exec 3<>"$fifo" || { flunk "harness: the job-pool fifo could not be made, so no concurrency cap"; wait; return 1; }
  rm -f "$fifo"
  for ((k = 0; k < width; k++)); do printf x >&3; done
  for i in "${!JC[@]}"; do
    [[ ${JSLOW[i]} == pool ]] || continue
    read -r -n 1 -u 3 _ || { flunk "harness: a pool token could not be read (the concurrency cap would be lost)"; break; }
    ( ( job_body "$i" ); printf x >&3 ) &
    JPIDS+=("$!")
  done
  wait
  exec 3>&-
}
# vscen DIR FN SCRIPT ARGS...: one scenario run of a paired mutant (or its control); its verdict, the
# rc and the output it leaves behind go to DIR for the judge in the parent; `done` is written last
vscen() {
  local d="$1" fn="$2"; shift 2
  mkdir -p "$d"; out=""; rc=0
  if "$fn" "$@" >/dev/null 2>&1; then printf '0' > "$d/res"; else printf '1' > "$d/res"; fi
  printf '%s' "$rc" > "$d/rc"; printf '%s' "$out" > "$d/out"; : > "$d/done"
}
VM_NAME=(); VM_ANCHOR=(); VM_ST=(); VM_CTL=(); VM_MUT=(); VQK=(); VQD=()
# vmut NAME SRC ANCHOR REPL FN ARGS...: like vverdict, but the control and the mutant run as jobs; the
# verdict (and its line) is produced by flush_jobs, in call order. A control is run once per (FN, ARGS).
vmut() {
  local nm="$1" src="$2" anchor="$3" repl="$4" fn="$5" base copy ctl key i cdir="" mdir; shift 5
  base="${src##*/}"; vn=$((vn + 1)); copy="$tmp/mut/m$vn-$base"; ctl="$tmp/mut/ctl-$base"
  [[ -e $ctl ]] || cp "$src" "$ctl"
  cp "$src" "$copy"
  VM_NAME+=("$nm"); VM_ANCHOR+=("$anchor"); ITK+=(vm); ITV+=("$((${#VM_NAME[@]} - 1))")
  if ! replace_in "$copy" "$anchor" "$repl" 2>/dev/null; then VM_ST+=(NOANCHOR); VM_CTL+=(""); VM_MUT+=(""); return 0; fi
  key="$fn|$*"
  for i in "${!CK[@]}"; do [[ ${CK[i]} == "$key" ]] && cdir="cached:${CR[i]}"; done
  if [[ -z $cdir ]]; then for i in "${!VQK[@]}"; do [[ ${VQK[i]} == "$key" ]] && cdir="${VQD[i]}"; done; fi
  if [[ -z $cdir ]]; then
    cdir="$JD/c${#VQK[@]}"; VQK+=("$key"); VQD+=("$cdir"); jadd vscen "$cdir" "$fn" "$ctl" "$@"
  fi
  mdir="$JD/v$((${#VM_NAME[@]} - 1))"; jadd vscen "$mdir" "$fn" "$copy" "$@"
  VM_ST+=(Q); VM_CTL+=("$cdir"); VM_MUT+=("$mdir")
}
# vjudge IDX: sets VV (NOANCHOR NOCONTROL HARNESS GREEN CRASH RED), and out/rc of the mutant's run
vjudge() {
  local i="$1" cdir="${VM_CTL[$1]}" mdir="${VM_MUT[$1]}" cres
  out=""; rc=0
  if [[ ${VM_ST[i]} == NOANCHOR ]]; then VV=NOANCHOR; return 0; fi
  if [[ $cdir == cached:* ]]; then cres="${cdir#cached:}"
  elif [[ -e $cdir/done ]]; then cres="$(cat "$cdir/res")"
  else VV=HARNESS; return 0; fi
  if [[ $cres != 0 ]]; then VV=NOCONTROL; return 0; fi
  if [[ ! -e $mdir/done ]]; then VV=HARNESS; return 0; fi
  rc="$(cat "$mdir/rc")"; out="$(cat "$mdir/out"; printf x)"; out="${out%x}"
  if [[ $(cat "$mdir/res") == 0 ]]; then VV=GREEN
  elif crashed "$rc" "$out"; then VV=CRASH; sdebug "crashed mutant of ${VM_NAME[i]}"
  else VV=RED; fi
}
flush_jobs() {
  local k v a b c nm
  if ((${#JC[@]} > 0)); then run_pool; fi
  for k in "${!ITK[@]}"; do
    v="${ITV[k]}"
    if [[ ${ITK[k]} == blk ]]; then
      if [[ -r $JD/$v.res && -r $JD/$v.out ]] && read -r a b c < "$JD/$v.res" && [[ $a =~ ^[0-9]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] && ((a + b + c > 0)); then
        cat "$JD/$v.out"; ok=$((ok + a)); bad=$((bad + b)); skipped=$((skipped + c))
      else flunk "harness: job $v left no result (it died before reporting, or counted no outcome at all)" "${JC[v]:0:100}"; fi
    else
      nm="${VM_NAME[v]}"; vjudge "$v"
      [ "$VV" = RED ] && echo "MUTATION-RED: $nm"
      case "$VV" in
        RED) echo "RED  mutation $nm"; ok=$((ok + 1)) ;;
        NOANCHOR) flunk "mutant $nm: anchor not found or the patch is a no-op, so the mutant did not run" "${VM_ANCHOR[v]}" ;;
        NOCONTROL) flunk "mutant $nm: its control is not green" ;;
        CRASH) flunk "mutant $nm crashed (a shell error or a signal, so its RED says nothing about the guarded behaviour)" "rc=$rc" ;;
        HARNESS) flunk "harness: mutant $nm or its control left no result (its job died)" ;;
        *) flunk "mutation $nm: GREEN (the cases did not notice)" ;;
      esac
    fi
  done
}
R="observability/alerts/postgres.rules.yml"
T="observability/alerts/postgres.rules.test.yml"
RM="observability/required-metrics.txt"
RB="observability/RUNBOOK.md"
OV="compose.observability.yml"
LK="observability/image.lock"
EV="observability/exporter/exporter.env"
AL="observability/exporter-allowlist.txt"
DIG="sha256:a88794758ad461c75f3825b51cde4bde730bdff04b3b24d00efe14217e41f615"

sect "parity cases: registration, harness, mutants"
# ---- 1+2. parity-check.sh, in one process ----------------------------------------------------
# A case = (script, expected outcome, one edit of the scratch tree). Cases are REGISTERED here
# and executed together by the harness below, which exec()s the python body of each script
# against an in-memory copy of the tree (a virtual `open`), so a case costs milliseconds.
# Records: P* arrays, same index. Kinds: case (judged alone), scen (only a scenario for a
# mutant), mut (judged with its control), ctl (the unmutated copy, judged through its mutants).
PN=(); PS=(); PW=(); PF=(); PO=(); PX=(); PT=(); PK=(); PL=()
padd() { PN+=("$1"); PS+=("$2"); PW+=("$3"); PF+=("$4"); PO+=("$5"); PX+=("$6"); PT+=("$7"); PK+=("$8"); PL+=("$9"); }
pc() { padd "$1" "$parity" "$2" "$3" "$4" "$5" none case ""; }                 # NAME WANT FILE OLD NEW
pcf() { padd "$1" "$parity" "$2" "$3" "$4" "$5" fake case ""; }                # ... with a failing promtool stand-in
pfind() { local i; for i in "${!PN[@]}"; do [[ ${PN[i]} == "$1" && ${PK[i]} != mut ]] && { echo "$i"; return 0; }; done; return 1; }
pmn=0
# pmx NAME ANCHOR REPL [ANCHOR2 REPL2 ...] -- WANT FILE OLD NEW [PT]: a patched copy of parity-check.sh
# judged on the scenario after `--`, paired with the unmutated copy on the same scenario
pmx() {
  local name="$1" anchor="$2" repl="$3" f c pt; shift 3
  f="$tmp/mut/p$((pmn += 1)).sh"; cp "$parity" "$f"
  replace_in "$f" "$anchor" "$repl" || { flunk "mutant $name: anchor not found or no-op, so the mutant did not run" "$anchor"; return 0; }
  while (($#)) && [[ $1 != -- ]]; do replace_in "$f" "$1" "$2" || { flunk "mutant $name: second anchor not found" "$1"; return 0; }; shift 2; done
  shift
  pt="${5:-none}"
  cp "$parity" "$tmp/mut/p-ctl$pmn.sh"
  padd "ctl:$name" "$tmp/mut/p-ctl$pmn.sh" "$1" "$2" "$3" "$4" "$pt" ctl ""; c=$((${#PN[@]} - 1))
  padd "$name" "$f" "$1" "$2" "$3" "$4" "$pt" mut "$c"
}

# ---- the harness: run every registered parity case in ONE python process ---------------------
cat > "$tmp/h.py" <<'PYH'
import builtins, contextlib, io, os, shutil, subprocess, sys, tempfile
import yaml

casefile, obsdir, overlayfile, scratch = sys.argv[1:5]
dbroot = os.path.dirname(obsdir)
tree = {}
for root, _, names in os.walk(dbroot):   # the whole db/ tree: the walk and the docs scan read all of it
    for n in names:
        try:
            with open(os.path.join(root, n), encoding="utf-8") as f:
                tree["db/" + os.path.relpath(os.path.join(root, n), dbroot)] = f.read()
        except UnicodeDecodeError:
            pass
with open(overlayfile, encoding="utf-8") as f:
    tree["db/compose.observability.yml"] = f.read()
for _n in ("compose.yml", "compose.timescale.yml"):
    with open(os.path.join(os.path.dirname(overlayfile), _n), encoding="utf-8") as f:
        tree["db/" + _n] = f.read()
# the docs and scripts the compose-command check reads (outside db/, one level up)
for _rel in ("scripts/db-scrape-test.sh", "scripts/db-bootstrap-test.sh"):   # the module README is db/README.md, read by the walk above
    with open(os.path.join(os.path.dirname(overlayfile), "..", _rel), encoding="utf-8") as f:
        tree["db/../" + _rel] = f.read()

codes, cache = {}, {}
cur = [""]
real_load = yaml.load


def cached_load(text, Loader=None):
    # parsing is the cost; the key includes the script's loader source, so a mutant of the
    # loader gets its own parse
    key = (cur[0], text)
    if key not in cache:
        cache[key] = real_load(text, Loader=Loader)
    return cache[key]


yaml.load = cached_load
real_load_all = yaml.load_all


def cached_load_all(text, Loader=None):
    # the lenient walk parses every non-YAML file under db/ (SQL, shell, text) once per loader variant, failures included
    key = ("all", cur[0], text)
    if key not in cache:
        try:
            cache[key] = (True, list(real_load_all(text, Loader=Loader)))
        except Exception as e:  # cached and re-raised: the script's own handler decides
            cache[key] = (False, e)
    ok, val = cache[key]
    if not ok:
        raise val
    return iter(val)


yaml.load_all = cached_load_all


def code_of(path):
    if path not in codes:
        with open(path, encoding="utf-8") as f:
            src = f.read()
        body = src.split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
        a = body.find("class UniqueKeyLoader")
        codes[path] = (compile(body, path, "exec"), body[a:body.find("def load(")] if a >= 0 else "")
    return codes[path]


def fake_run(cmd, **kw):
    return subprocess.CompletedProcess(cmd, 1, "", "boom from the stand-in\n")


def run(script, want, f, old, new, pt):
    files = dict(tree)
    # one edit, or several joined with \x01 in all three fields (a consistent edit of two files)
    for f, old, new in zip(f.split("\x01"), old.split("\x01"), new.split("\x01")):
        if f.startswith("-"):    # `-name`: remove a file that must exist (a no-op removal is a failed case, not a pass)
            if "db/" + f[1:] not in files:
                return "FAIL file to remove not in the tree: " + f[1:]
            del files["db/" + f[1:]]
        elif f.startswith("+"):    # `+name`: a file that does not exist in the tree is added (content = NEW)
            files["db/" + f[1:]] = new.replace("\x03", "\0")   # \x03 stands for a NUL byte (the case file is NUL-separated)
        elif f:
            k = "db/" + f
            if old not in files.get(k, ""):
                return "FAIL anchor not found in " + f + ": " + old[:60]
            files[k] = files[k].replace(old, new)
    code, lsrc = code_of(script)
    cur[0] = lsrc
    real_which, real_runner, real_listdir, real_walk = shutil.which, subprocess.run, os.listdir, os.walk
    tdir = None
    b = dict(vars(builtins))
    if pt == "real":
        tdir = tempfile.mkdtemp(dir=scratch)
        for k, v in files.items():
            p = os.path.join(tdir, k)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(v)
        base = tdir
    else:
        base = "/v"
        vf = {os.path.normpath(os.path.join(base, k)): v for k, v in files.items()}

        def vopen(path, mode="r", *a, **kw):
            p = os.path.normpath(str(path))
            if p in vf:
                return io.BytesIO(vf[p].encode("utf-8")) if "b" in mode else io.StringIO(vf[p])
            raise FileNotFoundError(2, "No such file or directory", str(path))

        b["open"] = vopen

        def vlistdir(path="."):
            d = os.path.normpath(str(path))
            names = {os.path.relpath(k, d).split(os.sep)[0] for k in vf if k.startswith(d + os.sep)}
            if not names:
                raise FileNotFoundError(2, "No such file or directory", str(path))
            return sorted(names)

        os.listdir = vlistdir

        def vwalk(top, topdown=True, onerror=None, followlinks=False):
            d = os.path.normpath(str(top))
            kids = {}
            for k in vf:
                if k.startswith(d + os.sep):
                    parts = os.path.relpath(k, d).split(os.sep)
                    kids.setdefault(parts[0], len(parts) == 1)
            files_ = sorted(n for n, isf in kids.items() if isf)
            dirs_ = sorted(n for n, isf in kids.items() if not isf)
            yield d, dirs_, files_
            for n in dirs_:
                yield from vwalk(os.path.join(d, n))

        os.walk = vwalk
        shutil.which = (lambda n, *a, **k: "/fake/promtool") if pt == "fake" else (lambda n, *a, **k: None)
        if pt == "fake":
            subprocess.run = fake_run
    g = {"__name__": "__main__", "__builtins__": b}
    sys.argv = ["parity-check", base + "/db/observability", base + "/db/compose.observability.yml", base + "/db/observability/image.lock"]
    buf = io.StringIO()
    rc = 0
    try:
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            try:
                exec(code, g)
            except SystemExit as e:
                rc = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
            except Exception as e:  # a crashing mutant is not a verdict about the case
                rc = 70
                buf.write("harness: " + repr(e))
    finally:
        shutil.which, subprocess.run, os.listdir, os.walk = real_which, real_runner, real_listdir, real_walk
        if tdir:
            shutil.rmtree(tdir, ignore_errors=True)
    out = buf.getvalue()
    if want == "OK":
        good = rc == 0 and "parity-check: OK" in out
    else:
        good = rc == 1 and all(w in out for w in want.split("\n"))
    return "PASS" if good else "FAIL rc=%s %s" % (rc, " ".join(out.split())[:200])


with open(casefile, "rb") as fh:
    fields = fh.read().decode("utf-8").split("\0")
for i in range(0, len(fields) - 1, 7):
    sc, want, f, old, new, pt, _ = fields[i:i + 7]
    print(run(sc, want, f, old, new, pt))
PYH
prun() { # runs every registered record, sets RES (same index as PN)
  local i
  for i in "${!PN[@]}"; do printf '%s\0%s\0%s\0%s\0%s\0%s\0\0' "${PS[i]}" "${PW[i]}" "${PF[i]}" "${PO[i]}" "${PX[i]}" "${PT[i]}"; done > "$tmp/pcases"
  RES=()
  while IFS= read -r i; do RES+=("$i"); done < <(python3 -B "$tmp/h.py" "$tmp/pcases" "$obs" "$dbdir/compose.observability.yml" "$tmp")
}
pjudge() {
  local i c
  ((${#RES[@]} == ${#PN[@]})) || { flunk "parity harness answered ${#RES[@]} of ${#PN[@]} cases" "${RES[*]:0:1}"; return 0; }
  for i in "${!PN[@]}"; do
    case "${PK[i]}" in
      case) if [[ ${RES[i]} == PASS ]]; then pass "${PN[i]}"; else flunk "${PN[i]}" "${RES[i]#FAIL }"; fi ;;
      mut)
        c="${PL[i]}"
        if [[ ${PN[i]} == metacrash:* ]]; then
          if [[ ${RES[c]} == PASS && ${RES[i]} == "FAIL rc=70 "* ]]; then pass "${PN[i]}: reported as crashed, not as RED"; else flunk "${PN[i]}: a crashing mutant was not reported as crashed" "${RES[i]#FAIL }"; fi
        elif [[ ${PN[i]} == meta:* ]]; then
          if [[ ${RES[c]} != PASS ]]; then pass "${PN[i]}: reported as: control is not green"; else flunk "${PN[i]}: a vacuous scenario was not detected"; fi
        elif [[ ${RES[c]} != PASS ]]; then flunk "mutant ${PN[i]}: its control is not green" "${RES[c]#FAIL }"
        elif [[ ${RES[i]} == "FAIL rc=70 "* ]]; then flunk "mutant ${PN[i]} crashed (the script raised, so the RED is not about the guarded behaviour)" "${RES[i]#FAIL rc=70 }"
        elif [[ ${RES[i]} == PASS ]]; then flunk "mutation ${PN[i]}: GREEN (the cases did not notice)"
        else echo "RED  mutation ${PN[i]}"; ok=$((ok + 1)); fi ;;
    esac
    # p693 guard: a mutant is a kill only when the parity harness judged it ("FAIL rc=0|1 ..."): an anchor / file-to-remove FAIL is the harness, not a verdict.
    if [[ ${PK[i]} == mut && ${PN[i]} != meta* && ${RES[${PL[i]}]} == PASS && ${RES[i]} != PASS && ${RES[i]} != "FAIL rc=70 "* && ${RES[i]} != "FAIL rc="[01]" "* ]]; then flunk "mutant ${PN[i]}: RED for a harness reason, not a verdict (guard); not counted as caught" "${RES[i]:0:120}"; continue; fi
    # p693 positive: the exact degraded outcome, measured on every mutant: the parity script RAN (its banner is there, promtool stood in as absent) and then either exited 0 without the finding or exited 1 with a coded finding of another rule; never a truncated or empty run.
    if [[ ${PK[i]} == mut && ${PN[i]} != meta* && ${RES[${PL[i]}]} == PASS && ${RES[i]} != PASS && ${RES[i]} != "FAIL rc=70 "* ]]; then
      case "${PN[i]}" in "parity: promtool check rules removed") c='FAIL rc=[01] parity-check: *';; *) c='FAIL rc=0 parity-check: promtool is not on PATH, `promtool check rules` skipped parity-check: YAML under db/: *';; esac
      # shellcheck disable=SC2053  # $c is a glob on purpose
      [[ ${RES[i]} == $c || ${RES[i]} == 'FAIL rc=1 parity-check: promtool is not on PATH, `promtool check rules` skipped FAIL '[A-Z]*[A-Z]': '* ]] || { flunk "mutant ${PN[i]}: the degraded outcome is not the expected one (guard); not counted as caught" "${RES[i]:0:120}"; continue; }
    fi
    [[ ${PK[i]} == mut && ${PN[i]} != meta* && ${RES[${PL[i]}]} == PASS && ${RES[i]} != PASS && ${RES[i]} != "FAIL rc=70 "* ]] && echo "MUTATION-RED: ${PN[i]}"
  done
}

# ---- parity cases ------------------------------------------------------------------------------
pc "parity-check passes on the tree" OK "" "" ""
pc "unknown metric in an alert -> UNKNOWN-METRIC" 'UNKNOWN-METRIC: alert PostgresDown uses `pg_upp`' "$R" "expr: pg_up == 0" "expr: pg_upp == 0"
pc "orphan required metric -> ORPHAN-METRIC" 'ORPHAN-METRIC: required metric `pg_orphan_x`' "$RM" "pg_up  " $'pg_orphan_x # nothing uses it\npg_up  '
pc "dashboard-only orphan is allowed" OK "$RM" "pg_up  " $'pg_orphan_x # dashboard-only: panel\npg_up  '
pc "alert without a firing test -> NO-FIRING-TEST" "NO-FIRING-TEST: alert PostgresWalDirectoryLarge" "$T" $'eval_time: 20m\n        alertname: PostgresWalDirectoryLarge' $'eval_time: 20m\n        alertname: PostgresWalDirectoryLargeX'
pc "alert without a non-firing test -> NO-QUIET-TEST" "NO-QUIET-TEST: alert PostgresWalDirectoryLarge" "$T" "{eval_time: 5m, alertname: PostgresWalDirectoryLarge, exp_alerts: []}" "{eval_time: 5m, alertname: PostgresWalDirectoryLargeX, exp_alerts: []}"
pc "test for an undefined alert -> TEST-ORPHAN" "TEST-ORPHAN: the test file names alert PostgresWalDirectoryLargeX" "$T" "{eval_time: 5m, alertname: PostgresWalDirectoryLarge, exp_alerts: []}" "{eval_time: 5m, alertname: PostgresWalDirectoryLargeX, exp_alerts: []}"
# an exp_alerts nobody STATED (omitted, bare, null, ~) is one finding per alert, however many cases; [ ] and a trailing comment stay quiet cases
PQ="{eval_time: 3m, alertname: PostgresDown, exp_alerts: []}"
pc "an exp_alerts left out of a case -> NO-QUIET-TEST" "NO-QUIET-TEST: 1 alert_rule_test case(s) for PostgresDown have no exp_alerts value" "$T" "$PQ" "$PQ"$'\n      - {eval_time: 4m, alertname: PostgresDown}'
pc "a null exp_alerts -> NO-QUIET-TEST" "NO-QUIET-TEST: 1 alert_rule_test case(s) for PostgresDown have no exp_alerts value" "$T" "$PQ" "$PQ"$'\n      - {eval_time: 4m, alertname: PostgresDown, exp_alerts: null}'
pc "a ~ exp_alerts -> NO-QUIET-TEST" "NO-QUIET-TEST: 1 alert_rule_test case(s) for PostgresDown have no exp_alerts value" "$T" "$PQ" "$PQ"$'\n      - {eval_time: 4m, alertname: PostgresDown, exp_alerts: ~}'
pc "two undeclared cases of one alert -> ONE finding naming 2" "NO-QUIET-TEST: 2 alert_rule_test case(s) for PostgresDown have no exp_alerts value" "$T" "$PQ" "$PQ"$'\n      - {eval_time: 4m, alertname: PostgresDown}\n      - {eval_time: 5m, alertname: PostgresDown, exp_alerts: null}'
# every firing entry carries the rule's severity: wrong, omitted exp_labels, null and ~ are each a finding
FE=$'          - exp_labels: {severity: critical, instance: db}'
pc "a firing entry with the wrong severity -> NO-FIRING-TEST" "NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'warning'" "$T" "$FE" $'          - exp_labels: {severity: warning, instance: db}'
pc "a firing entry with no exp_labels -> NO-FIRING-TEST" "NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'none'" "$T" "$FE" $'          - exp_annotations: {summary: x}\n          - exp_labels: {severity: critical, instance: db}'
pc "a firing entry with exp_labels null -> NO-FIRING-TEST" "NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'none'" "$T" "$FE" $'          - exp_labels: null'
pc "a firing entry with exp_labels ~ -> NO-FIRING-TEST" "NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'none'" "$T" "$FE" $'          - exp_labels: ~'
pc "a firing entry for an alert with no rule -> NO-FIRING-TEST" "NO-FIRING-TEST: exp_alerts names an alert with no rule: GhostAlert" "$T" $'      - {eval_time: 3m, alertname: PostgresDown, exp_alerts: []}' $'      - {eval_time: 3m, alertname: PostgresDown, exp_alerts: []}\n      - {eval_time: 6m, alertname: GhostAlert, exp_alerts: [{exp_labels: {severity: critical}}]}'
pc "a firing entry with a null severity -> NO-FIRING-TEST" "NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'none'" "$T" "$FE" $'          - exp_labels: {severity: ~}'
pc "two tiers under one name -> refused as a duplicate" "ANNOTATION: alert PostgresDown is defined twice" "$R" $'      - alert: PostgresDown\n' $'      - alert: PostgresDown\n        expr: pg_up == 0\n        for: 5m\n        labels: {severity: warning}\n        annotations: {summary: s, description: d, runbook: "db/observability/RUNBOOK.md#postgresdown"}\n      - alert: PostgresDown\n'
pc "a quiet case written exp_alerts: [ ] stays green" OK "$T" "$PQ" "{eval_time: 3m, alertname: PostgresDown, exp_alerts: [ ]}"
pc "alert without severity -> ANNOTATION" "ANNOTATION: alert PostgresDown has no severity" "$R" $'        labels:\n          severity: critical\n        annotations:\n          summary: "PostgreSQL is not' $'        labels: {}\n        annotations:\n          summary: "PostgreSQL is not'
pc "alert with an unknown severity -> ANNOTATION" "ANNOTATION: alert PostgresDown has no severity" "$R" "severity: critical
        annotations:
          summary: \"PostgreSQL is not" "severity: page-me
        annotations:
          summary: \"PostgreSQL is not"
pc "alert without summary -> ANNOTATION" "ANNOTATION: alert PostgresDown has no summary" "$R" '          summary: "PostgreSQL is not reachable by its exporter"' '          x-summary: "PostgreSQL is not reachable by its exporter"'
pc "alert without description -> ANNOTATION" "ANNOTATION: alert PostgresDown has no description" "$R" '          description: "pg_up has been 0' '          x-description: "pg_up has been 0'
pc "alert without runbook -> ANNOTATION" "ANNOTATION: alert PostgresDown has no runbook" "$R" 'runbook: "db/observability/RUNBOOK.md#postgresdown"' 'x-runbook: "db/observability/RUNBOOK.md#postgresdown"'
pc "runbook anchor missing -> RUNBOOK-ANCHOR" "RUNBOOK-ANCHOR: alert PostgresDown" "$RB" "## PostgresDown" "## Something else"
pc "exporter image by tag -> OVERLAY-DIGEST" "OVERLAY-DIGEST: exporter image" "$OV" "@$DIG" ""
pc "exporter image :latest -> OVERLAY-DIGEST" "OVERLAY-DIGEST: exporter image" "$OV" "postgres-exporter:v0.21.1@" "postgres-exporter:latest@"
pc "overlay digest differs from image.lock -> OVERLAY-DIGEST" "differs from image.lock" "$LK" "exporter.digest = $DIG" "exporter.digest = sha256:${DIG:7:63}0"
pc "placeholder digest in the lock -> OVERLAY-DIGEST" "not a sha256 digest" "$LK" "exporter.digest = $DIG" "exporter.digest = sha256:UNRESOLVED-resolve-in-a-container"
pc "overlay read_only off -> OVERLAY-READONLY" "OVERLAY-READONLY" "$OV" "read_only: true" "read_only: false"
pc "overlay cap_drop not ALL -> OVERLAY-CAPDROP" "OVERLAY-CAPDROP" "$OV" "cap_drop: [ALL]" "cap_drop: [NET_RAW]"
pc "overlay no-new-privileges gone -> OVERLAY-NNP" "OVERLAY-NNP" "$OV" 'security_opt: ["no-new-privileges:true"]' 'security_opt: []'
pc "overlay runs as root -> OVERLAY-USER" "OVERLAY-USER" "$OV" 'user: "65534:65534"' 'user: "0:0"'
pc "overlay without a user -> OVERLAY-USER" "OVERLAY-USER" "$OV" '    user: "65534:65534"' '    x-note: none'
pc "overlay publishes a port -> OVERLAY-PORTS" "OVERLAY-PORTS" "$OV" $'    expose:\n      - "9187"' $'    expose:\n      - "9187"\n    ports:\n      - "9187:9187"'
pc "overlay without the secret -> OVERLAY-SECRET" "OVERLAY-SECRET: exporter must mount" "$OV" $'    secrets:\n      - db_monitor_password' '    secrets: []'
pc "password in the environment -> OVERLAY-SECRET" "OVERLAY-SECRET: DATA_SOURCE_PASS puts a password" "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nDATA_SOURCE_PASS=hunter2'
pc "password in the URI -> OVERLAY-SECRET" "OVERLAY-SECRET: DATA_SOURCE_URI carries a password" "$EV" "DATA_SOURCE_URI=db:5432" "DATA_SOURCE_URI=postgresql://app_monitor:hunter2@db:5432"
pc "overlay without a healthcheck -> OVERLAY-HEALTHCHECK" "OVERLAY-HEALTHCHECK" "$OV" "    healthcheck:" "    x-healthcheck:"
pc "stat_checkpointer collector off -> OVERLAY-COLLECTORS" "OVERLAY-COLLECTORS: exporter command lacks --collector.stat_checkpointer" "$OV" "      - --collector.stat_checkpointer
" ""
pc "exporter not waiting for a healthy db -> OVERLAY-DEPENDS" "OVERLAY-DEPENDS" "$OV" "condition: service_healthy" "condition: service_started"
pc "privileged exporter -> OVERLAY-PRIVILEGE" "OVERLAY-PRIVILEGE" "$OV" "    read_only: true" $'    read_only: true\n    privileged: true'

# PromQL the extractor cannot see is REFUSED, never passed
pc "metric as a __name__ matcher -> EXPR-NAME-MATCHER" "EXPR-NAME-MATCHER: alert PostgresDown: write the metric name, not a __name__ matcher" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or {__name__=\"pg_bogus\"} > 0'"
pc "__name__ regex matcher -> EXPR-NAME-MATCHER" "EXPR-NAME-MATCHER" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or {__name__=~\"pg_.*\"} > 0'"
pc "__name__ != matcher -> EXPR-NAME-MATCHER" "EXPR-NAME-MATCHER" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or pg_up{__name__!=\"x\"} > 0'"
pc "selector with no metric name -> EXPR-UNSUPPORTED" "a selector with no metric name before" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or {job=\"x\"} > 0'"
pc "unknown function -> EXPR-UNSUPPORTED" "unknown function \`pg_fn(\`" "$R" "expr: pg_up == 0" "expr: pg_fn(pg_up) == 0"
pc "unsupported character (@) -> EXPR-UNSUPPORTED" "EXPR-UNSUPPORTED: alert PostgresDown: cannot read" "$R" "expr: pg_up == 0" "expr: 'pg_up @ 100 == 0'"
pc "duration outside a range -> EXPR-UNSUPPORTED" "outside a range" "$R" "expr: pg_up == 0" "expr: pg_up == 5m"
pc "unbalanced brackets -> EXPR-UNSUPPORTED" "EXPR-UNSUPPORTED" "$R" "expr: pg_up == 0" "expr: (pg_up == 0"
pc "Inf, inf and NaN are numbers, not metrics" OK "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 and pg_up < Inf and pg_up != NaN and pg_up > -inf and pg_up < 1e9'"
pc "a comment naming a bogus metric is stripped" OK "$R" "expr: pg_up == 0" "expr: |
          pg_up == 0 # pg_bogus is not a metric here"
pc "absent(x) uses x -> UNKNOWN-METRIC" 'UNKNOWN-METRIC: alert PostgresExporterAbsent uses `pg_nope`' "$R" "expr: absent(pg_up)" "expr: absent(pg_nope)"
pc "recording rule -> RECORDING-RULE" "recording rules are not checked yet" "$R" $'groups:\n' $'groups:\n  - name: rec\n    rules:\n      - record: job:pg_up:sum\n        expr: sum(pg_up)\n'
pcf "promtool check rules failing -> PROMTOOL-CHECK" "PROMTOOL-CHECK: promtool check rules failed: boom from the stand-in" "" "" ""
pc "sslmode=require -> OVERLAY-TLS" "OVERLAY-TLS" "$EV" "sslmode=verify-full" "sslmode=require"
pc "sslmode=disable -> OVERLAY-TLS" "OVERLAY-TLS" "$EV" "sslmode=verify-full" "sslmode=disable"
pc "sslmode given twice -> OVERLAY-TLS" "OVERLAY-TLS" "$EV" "sslmode=verify-full&" "sslmode=verify-full&sslmode=require&"
pc "sslmode=verify-fullx (a substring match would pass) -> OVERLAY-TLS" "OVERLAY-TLS" "$EV" "sslmode=verify-full&" "sslmode=verify-fullx&"
pc "sslrootcert missing -> OVERLAY-TLS" "exactly one non-empty sslrootcert" "$EV" "&sslrootcert=/tls/server.crt" ""
pc "exporter without cpus -> OVERLAY-LIMITS" "OVERLAY-LIMITS: exporter must set cpus" "$OV" $'    cpus: 0.5\n' ""
pc "exporter without mem_limit -> OVERLAY-LIMITS" "OVERLAY-LIMITS: exporter must set mem_limit" "$OV" $'    mem_limit: 128m\n' ""
pc "exporter without pids_limit -> OVERLAY-LIMITS" "OVERLAY-LIMITS: exporter must set pids_limit" "$OV" $'    pids_limit: 64\n' ""
pc "tls volume mounted read-write -> OVERLAY-TLS-MOUNT" "OVERLAY-TLS-MOUNT" "$OV" "dbtls:/tls:ro" "dbtls:/tls:rw"
pc "tls volume not mounted -> OVERLAY-TLS-MOUNT" "OVERLAY-TLS-MOUNT" "$OV" "      - dbtls:/tls:ro" "      - dbtls:/other:ro"

pcf "promtool check rules failing -> PROMTOOL-CHECK (stand-in)" "PROMTOOL-CHECK: promtool check rules failed: boom from the stand-in" "" "" ""
HAVE_PT=0; command -v promtool >/dev/null 2>&1 && HAVE_PT=1
if ((HAVE_PT)); then padd "a syntactically broken expression -> PROMTOOL-CHECK (real promtool)" "$parity" "PROMTOOL-CHECK" "$R" "expr: pg_up == 0" "expr: pg_up ==" real case ""
else echo "SKIP real promtool parity case: no promtool on PATH"; skipped=$((skipped + 1)); fi

# B1: the exporter's connection can only be changed through what the ALLOWLIST lists
LISTEN=$'      - --web.listen-address=:9187\n'
pc "flag --datasource.uri with sslmode=require -> OVERLAY-ARGS" 'OVERLAY-ARGS: exporter command carries `--datasource.uri` (value hidden)' "$OV" "$LISTEN" "$LISTEN      - --datasource.uri=db:5432/app?sslmode=require
"
pc "flag --datasource.uri with sslmode=disable -> OVERLAY-ARGS" 'OVERLAY-ARGS: exporter command carries `--datasource.uri` (value hidden)' "$OV" "$LISTEN" "$LISTEN      - --datasource.uri=db:5432/app?sslmode=disable
"
pc "flag --datasource.uri-file -> OVERLAY-ARGS" 'carries `--datasource.uri-file`' "$OV" "$LISTEN" "$LISTEN      - --datasource.uri-file=/x
"
pc "flag --config.file -> OVERLAY-ARGS" 'carries `--config.file`' "$OV" "$LISTEN" "$LISTEN      - --config.file=/x
"
pc "flag --web.config.file -> OVERLAY-ARGS" 'carries `--web.config.file`' "$OV" "$LISTEN" "$LISTEN      - --web.config.file=/x
"
pc "an unknown flag -> OVERLAY-ARGS" 'carries `--bogus.flag`' "$OV" "$LISTEN" "$LISTEN      - --bogus.flag
"
pc "an allowlisted flag with a changed value -> OVERLAY-ARGS" 'carries `--collector.stat_statements.limit` (value hidden)' "$OV" "--collector.stat_statements.limit=100" "--collector.stat_statements.limit=999"
pc "DATA_SOURCE_URI_FILE in exporter.env -> OVERLAY-ENV" 'OVERLAY-ENV: exporter defines the variable DATA_SOURCE_URI_FILE' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nDATA_SOURCE_URI_FILE=/x'
pc "DATA_SOURCE_NAME in exporter.env -> OVERLAY-ENV" 'OVERLAY-ENV: exporter defines the variable DATA_SOURCE_NAME' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nDATA_SOURCE_NAME=postgresql://u@db/app?sslmode=disable'
pc "PGSSLMODE in exporter.env -> OVERLAY-ENV" 'OVERLAY-ENV: exporter defines the variable PGSSLMODE' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nPGSSLMODE=disable'
pc "a variable without a value in exporter.env -> OVERLAY-ENV" 'OVERLAY-ENV: exporter defines the variable PGHOST' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nPGHOST'
pc "PGSSLMODE in the overlay environment -> OVERLAY-ENV" 'OVERLAY-ENV: exporter defines the variable PGSSLMODE' "$OV" $'    env_file:\n' $'    environment:\n      PGSSLMODE: disable\n    env_file:\n'
pc "overridden entrypoint -> OVERLAY-ENTRYPOINT" "OVERLAY-ENTRYPOINT" "$OV" '    user: "65534:65534"' $'    user: "65534:65534"\n    entrypoint: ["/bin/sh"]'
pc "an extra mount -> OVERLAY-MOUNTS" "OVERLAY-MOUNTS: exporter mounts ['/etc/x.yml']" "$OV" "      - dbtls:/tls:ro" $'      - dbtls:/tls:ro\n      - ./x.yml:/etc/x.yml:ro'
pc "an extra secret -> OVERLAY-MOUNTS" "OVERLAY-MOUNTS: exporter mounts ['/run/secrets/other']" "$OV" $'      - db_monitor_password\n' $'      - db_monitor_password\n      - other\n'
pc "a config -> OVERLAY-MOUNTS" "OVERLAY-MOUNTS: exporter must not use configs" "$OV" "    pids_limit: 64" $'    pids_limit: 64\n    configs:\n      - x'
pc "the allowlist allowing --datasource.uri -> ALLOWLIST" 'ALLOWLIST: exporter-allowlist.txt allows the flag `--datasource.uri=x`' "$AL" "arg --no-collector.xlog_location" $'arg --datasource.uri=x\narg --no-collector.xlog_location'
pc "the allowlist allowing PGSSLMODE -> ALLOWLIST" 'allows the variable `PGSSLMODE`' "$AL" "env DATA_SOURCE_USER=" $'env PGSSLMODE=disable\nenv DATA_SOURCE_USER='
pc "a malformed allowlist line -> ALLOWLIST" 'ALLOWLIST: exporter-allowlist.txt:' "$AL" "arg --no-collector.xlog_location" $'argument --x\narg --no-collector.xlog_location'

# B1 (third review): VALUES are pinned too, and nothing may come from the host environment or a `.env`
INTERP='OVERLAY-INTERPOLATION: exporter `env_file` contents contain `$` on the line of `DATA_SOURCE_URI`'
pc 'the reviewer'"'"'s ${H:-db} in exporter.env -> OVERLAY-INTERPOLATION and OVERLAY-ENV-VALUE' "$INTERP"$'\nOVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_URI (env_file)' "$EV" "DATA_SOURCE_URI=db:5432" 'DATA_SOURCE_URI=${H:-db}:5432'
pc 'a ${H:-db} in the overlay environment (mapping) -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `environment` contains `$`' "$OV" $'    env_file:\n' $'    environment:\n      DATA_SOURCE_URI: "${H:-db}:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt"\n    env_file:\n'
pc 'a ${H:-db} in the overlay environment (list) -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `environment` contains `$`' "$OV" $'    env_file:\n' $'    environment:\n      - "DATA_SOURCE_URI=${H:-db}:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt"\n    env_file:\n'
pc 'a bare $VAR in exporter.env -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `env_file` contents contain `$` on the line of `DATA_SOURCE_USER`' "$EV" "DATA_SOURCE_USER=app_monitor" 'DATA_SOURCE_USER=$ROLE'
pc 'a $$ (compose escape for a literal dollar) in exporter.env is refused too' 'OVERLAY-INTERPOLATION: exporter `env_file` contents contain `$` on the line of `DATA_SOURCE_USER`' "$EV" "DATA_SOURCE_USER=app_monitor" 'DATA_SOURCE_USER=app$$monitor'
pc "a changed host -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_URI (env_file)' "$EV" "DATA_SOURCE_URI=db:5432" "DATA_SOURCE_URI=evil:5432"
pc "a changed port -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_URI (env_file)' "$EV" "DATA_SOURCE_URI=db:5432" "DATA_SOURCE_URI=db:5433"
pc "a changed database -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_URI (env_file)' "$EV" "db:5432/app?" "db:5432/other?"
pc "a changed user -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_USER (env_file)' "$EV" "DATA_SOURCE_USER=app_monitor" "DATA_SOURCE_USER=postgres"
pc "a changed password-file path -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_PASS_FILE (env_file)' "$EV" "DATA_SOURCE_PASS_FILE=/run/secrets/db_monitor_password" "DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password"
pc "an allowed variable with no value (taken from the host by compose) -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_USER (env_file)' "$EV" "DATA_SOURCE_USER=app_monitor" "DATA_SOURCE_USER"
pc "a changed value in the overlay environment -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_USER (environment)' "$OV" $'    env_file:\n' $'    environment:\n      DATA_SOURCE_USER: postgres\n    env_file:\n'
pc "the allowlist pinning another value than exporter.env -> OVERLAY-ENV-VALUE" 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_USER (env_file)' "$AL" "env DATA_SOURCE_USER=app_monitor" "env DATA_SOURCE_USER=postgres"
pc "a .env beside the compose files -> OVERLAY-DOTENV" "OVERLAY-DOTENV" "+.env" "" "H=db:5432/app?sslmode=require&x="
pc "overlay extends -> OVERLAY-EXTENDS" "OVERLAY-EXTENDS" "$OV" "    read_only: true" $'    read_only: true\n    extends:\n      file: other.yml\n      service: x'
pc "overlay include -> OVERLAY-INCLUDE" "OVERLAY-INCLUDE" "$OV" $'\nservices:\n' $'\ninclude:\n  - other.yml\nservices:\n'
pc "overlay extra_hosts re-pointing db -> OVERLAY-NETWORK" 'OVERLAY-NETWORK: exporter sets `extra_hosts`' "$OV" "    read_only: true" $'    read_only: true\n    extra_hosts:\n      - "db:10.0.0.9"'
pc "overlay dns -> OVERLAY-NETWORK" 'OVERLAY-NETWORK: exporter sets `dns`' "$OV" "    read_only: true" $'    read_only: true\n    dns: [10.0.0.9]'
pc "overlay networks with an alias -> OVERLAY-NETWORK" 'OVERLAY-NETWORK: exporter sets `networks`' "$OV" "    read_only: true" $'    read_only: true\n    networks:\n      default:\n        aliases: [db]'
pc "overlay network_mode -> OVERLAY-NETWORK" 'OVERLAY-NETWORK: exporter sets `network_mode`' "$OV" "    read_only: true" $'    read_only: true\n    network_mode: "service:db"'
pc "overlay with a second service -> OVERLAY-SERVICES" 'OVERLAY-SERVICES: the overlay defines the service `other`' "$OV" $'\nservices:\n' $'\nservices:\n  other:\n    image: x\n'
pc "secret behind the password file swapped to the superuser's -> OVERLAY-MOUNT-SOURCE" 'OVERLAY-MOUNT-SOURCE: the mount at /run/secrets/db_monitor_password comes from `secret:db_superuser_password`' "$OV" $'    secrets:\n      - db_monitor_password' $'    secrets:\n      - source: db_superuser_password\n        target: db_monitor_password'
pc "compose.yml: the monitor secret pointing at the superuser's file -> OVERLAY-MOUNT-SOURCE" 'OVERLAY-MOUNT-SOURCE: compose.yml top-level secret `db_monitor_password`' "compose.yml" '${DB_SECRETS_DIR:-./secrets}/db_monitor_password' '${DB_SECRETS_DIR:-./secrets}/db_superuser_password'
pc "tls volume replaced by a bind of / -> OVERLAY-MOUNT-SOURCE" 'OVERLAY-MOUNT-SOURCE: the mount at /tls comes from `bind:/`' "$OV" "      - dbtls:/tls:ro" "      - /:/tls:ro"
pc "tls volume replaced by another named volume -> OVERLAY-MOUNT-SOURCE" 'OVERLAY-MOUNT-SOURCE: the mount at /tls comes from `volume:pgdata`' "$OV" "      - dbtls:/tls:ro" "      - pgdata:/tls:ro"
pc "overlay redefining a top-level secret -> OVERLAY-TOPLEVEL" 'OVERLAY-TOPLEVEL: the overlay defines a top-level `secrets:`' "$OV" "      start_period: 5s" $'      start_period: 5s\nsecrets:\n  db_monitor_password:\n    file: /etc/shadow'
pc 'a $ in a top-level volume of the overlay -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: top-level `volumes:` contains `$`' "$OV" "      start_period: 5s" $'      start_period: 5s\nvolumes:\n  dbtls:\n    name: ${V}'
pc 'a $ in the user -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `user` contains `$`' "$OV" 'user: "65534:65534"' 'user: "${U:-65534}"'
pc 'a $ in the command -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `command` contains `$`' "$OV" "--collector.stat_statements.limit=100" '--collector.stat_statements.limit=$L'
pc 'a $ in the volumes -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `volumes` contains `$`' "$OV" "dbtls:/tls:ro" '${V:-dbtls}:/tls:ro'
pc 'a $ in the secrets -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `secrets` contains `$`' "$OV" $'    secrets:\n      - db_monitor_password' $'    secrets:\n      - ${S:-db_monitor_password}'
pc 'a $ in the image -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `image` contains `$`' "$OV" "postgres-exporter:v0.21.1@" 'postgres-exporter:v${T}@'
pc 'a $ in the entrypoint -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `entrypoint` contains `$`' "$OV" '    user: "65534:65534"' $'    user: "65534:65534"\n    entrypoint: ["$X"]'
pc 'a $ in the env_file path -> OVERLAY-INTERPOLATION' 'OVERLAY-INTERPOLATION: exporter `env_file` path contains `$`' "$OV" "./observability/exporter/exporter.env" '${D:-.}/observability/exporter/exporter.env'
pc "the allowlist allowing another entrypoint -> ALLOWLIST" 'ALLOWLIST: exporter-allowlist.txt allows the entrypoint `/bin/sh`' "$AL" "entrypoint /bin/postgres_exporter" "entrypoint /bin/sh"
pc "the allowlist naming LD_PRELOAD as an image variable -> ALLOWLIST" 'allows the variable `LD_PRELOAD`' "$AL" "image-env PATH" "image-env LD_PRELOAD"
pc "the allowlist pinning LD_PRELOAD as an env value -> ALLOWLIST" 'allows the variable `LD_PRELOAD`' "$AL" "env DATA_SOURCE_USER=" $'env LD_PRELOAD=/x\nenv DATA_SOURCE_USER='
pc "an env line without a value in the allowlist -> ALLOWLIST" 'is `NAME=VALUE`' "$AL" "env DATA_SOURCE_USER=app_monitor" "env DATA_SOURCE_USER"
pc 'a $ in a pinned env value of the allowlist -> ALLOWLIST' 'the value pinned for `DATA_SOURCE_USER` contains `$`' "$AL" "env DATA_SOURCE_USER=app_monitor" 'env DATA_SOURCE_USER=${R}'
pc "a secret mount whose secret-file line is gone -> ALLOWLIST" 'has no `secret-file db_monitor_password <file>` line' "$AL" 'secret-file db_monitor_password ${DB_SECRETS_DIR:-./secrets}/db_monitor_password' '#'

# B2: an OPERAND position never holds a keyword; subqueries; functions; query templates
KW='refused (it cannot be told from the operator)'
PQV=()   # expressions that are VALID PromQL (promtool must accept them, see below)
pe() { # NAME WANT EXPR: replace the PostgresDown expression
  [[ $2 == OK ]] && PQV+=("$3")
  pc "$1" "$2" "$R" "expr: pg_up == 0" "expr: '$3'"
}
PQV+=('pg_up == 0 or offset > 0' 'pg_up == 0 or and > 0' 'pg_up == 0 unless unless > 0' 'pg_up == 0 or by > 0')   # valid PromQL: series named like keywords
pe "keyword offset as an operand -> EXPR-UNSUPPORTED" '`offset` where an operand is expected: a metric named like a PromQL keyword is '"$KW" 'pg_up == 0 or offset > 0'
pe "keyword and as an operand -> EXPR-UNSUPPORTED" '`and` where an operand is expected' 'pg_up == 0 or and > 0'
pe "keyword unless as an operand -> EXPR-UNSUPPORTED" '`unless` where an operand is expected' 'pg_up == 0 unless unless > 0'
pe "keyword by as an operand -> EXPR-UNSUPPORTED" '`by` where an operand is expected' 'pg_up == 0 or by > 0'
pe "keyword at the start -> EXPR-UNSUPPORTED" '`on` where an operand is expected' 'on > 0'
pe "keyword after a comma -> EXPR-UNSUPPORTED" '`without` where an operand is expected' 'clamp_max(pg_up, without) == 0'
pe "keyword after on() without a label list -> EXPR-UNSUPPORTED" '`on` without a label list' 'pg_up == 0 and on > 0'
pe "a keyword where an operator belongs -> EXPR-UNSUPPORTED" 'keyword `by` in a position PromQL does not allow' 'pg_up by pg_up'
pe "offset after a selector is fine" OK 'pg_up offset 5m == 0'
pe "offset after a range, with a sign, is fine" OK 'max_over_time(pg_up[5m] offset -1h) == 0'
pe "a and b is fine" OK 'pg_up == 0 and pg_up < 5'
pe "a unless b is fine" OK 'pg_up == 0 unless pg_up > 5'
pe "a or b is fine" OK 'pg_up == 0 or pg_up < 1'
pe "set operators with on/ignoring are fine" OK 'pg_up == 0 and on(instance) pg_up < 1 unless ignoring(job) pg_up > 5 or on(a) pg_up > 2'
pe "arithmetic with on/ignoring/group_left/group_right is fine" OK 'pg_up / on(a) group_left (b) pg_up > 2 and pg_up * ignoring(c) group_right pg_up > 1'
pe "bool modifier is fine" OK 'pg_up > bool 0 == 0'
pe "aggregation by/without, prefix and postfix, are fine" OK 'sum by (a) (pg_up) > 0 and sum(pg_up) without (b) > 0'
pe "a subquery [5m:1m] is read" OK 'max_over_time(pg_up[5m:1m]) == 0'
pe "a subquery [5m:] is read" OK 'max_over_time(pg_up[5m:]) == 0'
pe "a subquery over a call is read, and its metric checked" 'UNKNOWN-METRIC: alert PostgresDown uses `pg_sub_x`' 'max_over_time(rate(pg_sub_x[5m])[30m:1m]) == 0'
pe "a subquery with an offset is read" OK 'max_over_time(pg_up[5m:1m] offset 1h) == 0'
# PromQL keywords are case-insensitive: promtool accepts these, so the extractor must too
pe "uppercase AND between two selectors" OK 'pg_up == 0 AND pg_up < 5'
pe "mixed-case Or between two selectors" OK 'pg_up == 0 Or pg_up < 1'
pe "uppercase UNLESS between two selectors" OK 'pg_up == 0 UNLESS pg_up > 5'
pe "uppercase BY after an aggregation" OK 'sum BY (instance) (pg_up) == 0'
pe "uppercase OFFSET after a selector" OK 'pg_up OFFSET 5m == 0'
pe "uppercase keyword in OPERAND position is still refused" '`AND` where an operand is expected' 'pg_up == 0 or AND > 0'
pe "a colon outside a range -> EXPR-UNSUPPORTED" '`:` outside a range' 'pg_up == 0 :]'
# the functions the extractor must understand: each takes its metric where the tokenizer looks
FN=('quantile_over_time(0.5, @@[5m])' 'stddev_over_time(@@[5m])' 'stdvar_over_time(@@[5m])' 'hour(@@)' 'day_of_week(@@)' 'day_of_month(@@)'
    'minute(@@)' 'month(@@)' 'year(@@)' 'timestamp(@@)' 'changes(@@[5m])' 'resets(@@[5m])' 'delta(@@[5m])' 'deriv(@@[5m])'
    'predict_linear(@@[5m], 3600)' 'avg_over_time(@@[5m])' 'max_over_time(@@[5m])' 'min_over_time(@@[5m])' 'sum_over_time(@@[5m])'
    'count_over_time(@@[5m])' 'last_over_time(@@[5m])' 'present_over_time(@@[5m])' 'label_join(@@, "a", ",", "b")' 'sort(@@)'
    'sort_desc(@@)' 'round(@@, 5)' 'ceil(@@)' 'floor(@@)' 'abs(@@)' 'sgn(@@)' 'ln(@@)' 'log2(@@)' 'log10(@@)' 'exp(@@)' 'sqrt(@@)')
ex_known=""; ex_unknown=""; unk_want=""; fi_=0
for f in "${FN[@]}"; do
  fi_=$((fi_ + 1))
  ex_known="${ex_known:+$ex_known or }(${f//@@/pg_up})"; ex_unknown="${ex_unknown:+$ex_unknown or }(${f//@@/pg_fn$fi_})"
  unk_want="${unk_want:+$unk_want$'\n'}UNKNOWN-METRIC: alert PostgresDown uses \`pg_fn$fi_\`"
done
pe "every newly allowed function with a known metric is OK" OK "$ex_known"
pe "every newly allowed function reports an unknown metric (all ${#FN[@]} named)" "$unk_want" "$ex_unknown"
# an annotation template that runs a query is an expression nothing here can check
pc "a query template in an annotation -> ANNOTATION" 'ANNOTATION: alert PostgresDown: annotation summary uses a `query` template' "$R" '          summary: "PostgreSQL is not reachable by its exporter"' $'          summary: \'{{ query "pg_nope" }}\''
pc "a query template in a label -> ANNOTATION" 'label owner uses a `query` template' "$R" $'          severity: critical\n        annotations:\n          summary: "PostgreSQL is not' $'          severity: critical\n          owner: \'{{ with query "x" }}{{ end }}\'\n        annotations:\n          summary: "PostgreSQL is not'
pc "a label named query in a template is not a query call" OK "$R" '          description: "pg_up has been 0' $'          description: "{{ $labels.query }} pg_up has been 0'

# ---- external metrics (the backup stamp) and the removed replication-lag alert ----------------------
XM="observability/external-metrics.txt"
BK="bootstrap/backup.sh"
BKM="postgres_backup_last_success_timestamp_seconds"
XMLINE="$BKM   # alerts PostgresBackupStale"
XMWHY="alerts PostgresBackupStale and PostgresBackupMetricAbsent; written by bootstrap/backup.sh (stamp .prom file, mode 0644) into the operator's textfile collector directory"
# the writer check is judged with a backup.sh ADDED to the scratch tree (`+name`), so these cases mean the same
# whether or not the real file exists yet
BK_OK=$'#!/usr/bin/env bash\nset -eu\nprintf \'%s %s\\n\' "'"$BKM"$'" "$(date +%s)" > "$p.tmp"\n'
BK_COMMENT_ONLY=$'#!/usr/bin/env bash\nset -eu\n# '"$BKM"$'\ntrue\n'
BK_TRAILING_COMMENT=$'#!/usr/bin/env bash\nset -eu\ntrue # '"$BKM"$'\n'
BK_HASH_IN_STRING=$'#!/usr/bin/env bash\nset -eu\nprintf \'%s # %s\\n\' "'"$BKM"$'" 1 > "$p.tmp"\n'
pc "external metric listed, writer file removed -> EXTERNAL-WRITER" 'EXTERNAL-WRITER: db/bootstrap/backup.sh does not exist' "-$BK" "" ""
pc "external metric, backup.sh writes it -> OK" OK "+$BK" "" "$BK_OK"
pc "external metric only in a comment of backup.sh -> EXTERNAL-WRITER" "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" "$BK_COMMENT_ONLY"
pc "external metric only in a trailing comment of backup.sh -> EXTERNAL-WRITER" "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" "$BK_TRAILING_COMMENT"
pc "external metric inside a quoted string with a # is still written -> OK" OK "+$BK" "" "$BK_HASH_IN_STRING"
pc "backup.sh that never names the metric -> EXTERNAL-WRITER" "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" $'#!/usr/bin/env bash\ntrue\n'
pc "backup.sh naming only a longer metric (substring) -> EXTERNAL-WRITER" "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" $'#!/usr/bin/env bash\nprintf "%s 1\\n" '"${BKM}_total"$' > f\n'
pc "external metric also in required-metrics -> EXTERNAL-OVERLAP" "EXTERNAL-OVERLAP: external-metrics.txt:" "$RM" "pg_up  " $'postgres_backup_last_success_timestamp_seconds # dup\npg_up  '
pc "external metric used by no alert -> EXTERNAL-ORPHAN" 'EXTERNAL-ORPHAN: external metric `pg_ext_unused_x`' "$XM" "$XMLINE" $'pg_ext_unused_x   # nothing uses it\n'"$XMLINE"
pc "external metric named only in a YAML comment of the rules -> EXTERNAL-ORPHAN" 'EXTERNAL-ORPHAN: external metric `pg_ext_cm_x`' "$XM"$'\x01'"$R" "$XMLINE"$'\x01'"      - alert: PostgresXidWraparoundApproaching" $'pg_ext_cm_x   # only a comment names it\n'"$XMLINE"$'\x01'$'      # pg_ext_cm_x\n      - alert: PostgresXidWraparoundApproaching'
pc "external-metrics line without a reason -> REQUIRED-FORMAT" 'REQUIRED-FORMAT: external-metrics.txt:' "$XM" "# $XMWHY" "#"
pc "external metric listed twice -> REQUIRED-FORMAT" 'external-metrics.txt:' "$XM" "$XMLINE" $'postgres_backup_last_success_timestamp_seconds   # again\n'"$XMLINE"
pc "backup alert on a metric in neither file -> UNKNOWN-METRIC" 'UNKNOWN-METRIC: alert PostgresBackupStale uses `postgres_backup_last_success_timestamp_secondz`' "$R" "expr: time() - $BKM > 90000" "expr: time() - postgres_backup_last_success_timestamp_secondz > 90000"
# the lag alert can never fire here (no standby): re-adding it WITHOUT its metric in the contract is refused. The parity
# rule cannot express "no component can emit this", so re-adding the metric to required-metrics.txt too is NOT caught: the
# README and RUNBOOK say what a standby change must bring
LAGALERT=$'      - alert: PostgresReplicationLagHigh\n        expr: pg_replication_lag_seconds > 30\n        for: 5m\n        labels:\n          severity: warning\n        annotations:\n          summary: "lag"\n          description: "lag"\n          runbook: "db/observability/RUNBOOK.md#postgresreplicationlaghigh"\n\n'
pc "replication-lag alert re-added -> UNKNOWN-METRIC" 'UNKNOWN-METRIC: alert PostgresReplicationLagHigh uses `pg_replication_lag_seconds`' "$R" "      - alert: PostgresXidWraparoundApproaching" "$LAGALERT      - alert: PostgresXidWraparoundApproaching"
pc "backup alert's runbook heading removed -> RUNBOOK-ANCHOR" "RUNBOOK-ANCHOR: alert PostgresBackupStale" "$RB" "## PostgresBackupStale" "## Something else"
pc "backup-absent alert's runbook heading removed -> RUNBOOK-ANCHOR" "RUNBOOK-ANCHOR: alert PostgresBackupMetricAbsent" "$RB" "## PostgresBackupMetricAbsent" "## Something else"
pc "PostgresBackupStale firing case removed -> NO-FIRING-TEST" "NO-FIRING-TEST: alert PostgresBackupStale" "$T" $'eval_time: 17m\n        alertname: PostgresBackupStale\n        exp_alerts:' $'eval_time: 17m\n        alertname: PostgresBackupStaleX\n        exp_alerts:'
pc "PostgresBackupMetricAbsent firing case removed -> NO-FIRING-TEST" "NO-FIRING-TEST: alert PostgresBackupMetricAbsent" "$T" $'eval_time: 80m\n        alertname: PostgresBackupMetricAbsent\n        exp_alerts:\n          - exp_labels' $'eval_time: 80m\n        alertname: PostgresBackupMetricAbsentX\n        exp_alerts:\n          - exp_labels'

# ---- parity mutants: every one paired with the unmutated copy on the same scenario -----------------
PMX_FIRE=("NO-FIRING-TEST: alert PostgresWalDirectoryLarge" "$T" $'eval_time: 20m\n        alertname: PostgresWalDirectoryLarge' $'eval_time: 20m\n        alertname: PostgresWalDirectoryLargeX')
PMX_QUIET=("NO-QUIET-TEST: alert PostgresWalDirectoryLarge" "$T" "{eval_time: 5m, alertname: PostgresWalDirectoryLarge, exp_alerts: []}" "{eval_time: 5m, alertname: PostgresWalDirectoryLargeX, exp_alerts: []}")
PMX_ORPHAN=("ORPHAN-METRIC" "$RM" "pg_up  " $'pg_orphan_x # nothing uses it\npg_up  ')
PMX_NAME=("EXPR-NAME-MATCHER" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or {__name__=\"pg_bogus\"} > 0'")
PMX_INF=(OK "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 and pg_up < Inf and pg_up != NaN and pg_up > -inf and pg_up < 1e9'")
PMX_SSL=("OVERLAY-TLS" "$EV" "sslmode=verify-full&" "sslmode=verify-fullx&")
PMX_SEV=("NO-FIRING-TEST: a firing exp_alerts entry of PostgresDown has exp_labels severity 'warning'" "$T" "$FE" $'          - exp_labels: {severity: warning, instance: db}')
pmx "parity rule 'firing entry carries the rule severity' removed" '            if n in alerts and sv_ != ' '            if False and sv_ != ' -- "${PMX_SEV[@]}"
pmx "parity rule 'alert has a firing test' removed" '    if name not in fires:' '    if False:' -- "${PMX_FIRE[@]}"
pmx "parity rule 'alert has a non-firing test' removed" '    if name not in quiet:' '    if False:' -- "${PMX_QUIET[@]}"
pmx "parity digest check removed" 'if not re.fullmatch(r"[^@\s]+:[^@\s:/]+@sha256:[0-9a-f]{64}", image) or ":latest@" in image:' 'if False:' 'if image != want:' 'if False:' -- "OVERLAY-DIGEST: exporter image" "$OV" "@$DIG" ""
pmx "parity rule 'metric is in the contract' removed" '    for m in sorted(ms - set(required) - set(external)):' '    for m in []:' -- "UNKNOWN-METRIC" "$R" "expr: pg_up == 0" "expr: pg_upp == 0"
pmx "parity rule 'external metric is used by an alert' removed" '    if m not in used:
        fail("EXTERNAL-ORPHAN"' '    if False:
        fail("EXTERNAL-ORPHAN"' -- 'EXTERNAL-ORPHAN: external metric `pg_ext_unused_x`' "$XM" "$XMLINE" $'pg_ext_unused_x   # nothing uses it\n'"$XMLINE"
pmx "parity rule 'external is not also required' removed" '    if name in required:
        fail("EXTERNAL-OVERLAP"' '    if False:
        fail("EXTERNAL-OVERLAP"' -- "EXTERNAL-OVERLAP: external-metrics.txt:" "$RM" "pg_up  " $'postgres_backup_last_success_timestamp_seconds # dup\npg_up  '
pmx "parity: backup.sh comments not stripped before the writer check" '_writer_code = code_only(_f.read())' '_writer_code = _f.read()' -- "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" "$BK_COMMENT_ONLY"
pmx "parity: writer check removed" '        if not re.search(r"(?<![\w:])" + re.escape(m) + r"(?![\w:])", _writer_code):' '        if False:' -- "EXTERNAL-WRITER: external metric \`$BKM\`" "+$BK" "" $'#!/usr/bin/env bash\ntrue\n'
pmx "parity: the hard check for a missing writer file removed" '    if external:
        fail("EXTERNAL-WRITER", "db/bootstrap/backup.sh does not exist' '    if False:
        fail("EXTERNAL-WRITER", "db/bootstrap/backup.sh does not exist' -- 'EXTERNAL-WRITER: db/bootstrap/backup.sh does not exist' "-$BK" "" ""
pmx "parity rule 'no orphan metric' removed" '    if m not in used and not dash:' '    if False:' -- "${PMX_ORPHAN[@]}"
pmx "port published by default: overlay ports check removed" 'if svc.get("ports"):' 'if False:' -- "OVERLAY-PORTS" "$OV" $'    expose:\n      - "9187"' $'    expose:\n      - "9187"\n    ports:\n      - "9187:9187"'
pmx "parity runbook anchor check removed" 'if not path.endswith("RUNBOOK.md") or not anchor or anchor not in anchors:' 'if False:' -- "RUNBOOK-ANCHOR" "$RB" "## PostgresDown" "## Something else"
pmx "parity: __name__ refusal removed" '    if "__name__" in expr:' '    if False:' -- "${PMX_NAME[@]}"
pmx "parity: Inf/NaN read as metrics (false positive on the clean expression)" 'if low in ("inf", "nan"):' 'if False:' -- "${PMX_INF[@]}"
pmx "parity: nameless selector accepted" 'if not prev_metric:' 'if False:' -- "a selector with no metric name before" "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or {job=\"x\"} > 0'"
pmx "parity: unknown function accepted" 'bad = f"unknown function `{text}(`"' 'bad = None' -- "unknown function" "$R" "expr: pg_up == 0" "expr: pg_fn(pg_up) == 0"
pmx "parity: promtool check rules removed" 'if promtool:' 'if False:' -- "PROMTOOL-CHECK" "" "" "" fake
pmx "parity: recording rules no longer refused" 'if isinstance(r, dict) and "record" in r:' 'if False:' -- "recording rules are not checked yet" "$R" $'groups:\n' $'groups:\n  - name: rec\n    rules:\n      - record: job:pg_up:sum\n        expr: sum(pg_up)\n'
pmx "parity: sslmode matched as a substring (verify-fullx passes)" 'if qs.get("sslmode") != ["verify-full"]:' 'if "sslmode=verify-full" not in uri:' -- "${PMX_SSL[@]}"
pmx "parity: sslmode matched as a substring (duplicate passes)" 'if qs.get("sslmode") != ["verify-full"]:' 'if "sslmode=verify-full" not in uri:' -- "OVERLAY-TLS" "$EV" "sslmode=verify-full&" "sslmode=verify-full&sslmode=require&"
pmx "parity: resource limits rule removed" '    if not svc.get(k):' '    if False:' -- "OVERLAY-LIMITS" "$OV" $'    cpus: 0.5\n' ""
pmx "parity: read-only tls mount rule removed" 'if not tls_ro:' 'if False:' -- "OVERLAY-TLS-MOUNT" "$OV" "dbtls:/tls:ro" "dbtls:/tls:rw"
# the allowlist (B1)
pmx "parity: command allowlist check removed (a --datasource.uri flag passes)" '    if c not in allow["arg"]:' '    if False:' -- 'OVERLAY-ARGS: exporter command carries `--datasource.uri`' "$OV" "$LISTEN" "$LISTEN      - --datasource.uri=db:5432/app?sslmode=require
"
pmx "parity: variable allowlist check removed (DATA_SOURCE_URI_FILE passes)" 'for k in sorted({k for k, _, _ in env_entries} - set(allow["env"])):' 'for k in []:' -- 'OVERLAY-ENV: exporter defines the variable PGSSLMODE' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nPGSSLMODE=disable'
pmx "parity: variables of a bare env_file line not counted" 'env_entries.append((k.strip(), v.strip() if eq else None, "env_file"))' 'eq and env_entries.append((k.strip(), v.strip(), "env_file"))' -- 'OVERLAY-ENV: exporter defines the variable PGHOST' "$EV" "DATA_SOURCE_USER=app_monitor" $'DATA_SOURCE_USER=app_monitor\nPGHOST'
pmx "parity: mounts check removed (a config file mount passes)" 'if dests != want_dests:' 'if False:' -- "OVERLAY-MOUNTS: exporter mounts ['/etc/x.yml']" "$OV" "      - dbtls:/tls:ro" $'      - dbtls:/tls:ro\n      - ./x.yml:/etc/x.yml:ro'
pmx "parity: secrets not counted as mounts" '        pairs.append(("secret:" + str(sc), "/run/secrets/" + str(sc)))' '        pass' -- "OVERLAY-MOUNTS: exporter mounts ['/run/secrets/other']" "$OV" $'      - db_monitor_password\n' $'      - db_monitor_password\n      - other\n'
pmx "parity: entrypoint override no longer refused" 'if "entrypoint" in svc:' 'if False:' -- "OVERLAY-ENTRYPOINT" "$OV" '    user: "65534:65534"' $'    user: "65534:65534"\n    entrypoint: ["/bin/sh"]'
pmx "parity: the allowlist may name --datasource flags" 'if a.startswith(("--datasource",' 'if a.startswith(("--zzz",' -- 'ALLOWLIST: exporter-allowlist.txt allows the flag `--datasource.uri=x`' "$AL" "arg --no-collector.xlog_location" $'arg --datasource.uri=x\narg --no-collector.xlog_location'
# the third review: values, interpolation, sources
pmx "parity: \`\$\` refusal removed (a \${VAR} in the user passes)" '    if "$" in str(svc.get(k)):' '    if False:' -- 'OVERLAY-INTERPOLATION: exporter `user` contains `$`' "$OV" 'user: "65534:65534"' 'user: "${U:-65534}"'
pmx "parity: \`\$\` in exporter.env no longer refused (the \${H:-db} construct passes)" '            if "$" in line:' '            if False:' -- "$INTERP" "$EV" "DATA_SOURCE_URI=db:5432" 'DATA_SOURCE_URI=${H:-db}:5432'
pmx "parity: values compared by name only (a changed host passes)" '    if k in allow["env"] and v != allow["env"][k]:' '    if False:' -- 'OVERLAY-ENV-VALUE: exporter variable DATA_SOURCE_URI (env_file)' "$EV" "DATA_SOURCE_URI=db:5432" "DATA_SOURCE_URI=evil:5432"
pmx "parity: .env refusal removed" 'if exists(os.path.join(overlay_dir, ".env")):' 'if False:' -- "OVERLAY-DOTENV" "+.env" "" "H=db:5432/app?sslmode=require&x="
pmx "parity: bind-source pin removed (a bind of / passes)" '    if dst_ in want_dests and (src_, dst_) not in allow["mount"]:' '    if False:' -- 'OVERLAY-MOUNT-SOURCE: the mount at /tls comes from `bind:/`' "$OV" "      - dbtls:/tls:ro" "      - /:/tls:ro"
pmx "parity: secret-source pin removed (the monitor secret may point at the superuser's file)" 'if got != allow["secret-file"][name_] or (isinstance(entry, dict) and set(entry) != {"file"}):' 'if False:' -- 'OVERLAY-MOUNT-SOURCE: compose.yml top-level secret `db_monitor_password`' "compose.yml" '${DB_SECRETS_DIR:-./secrets}/db_monitor_password' '${DB_SECRETS_DIR:-./secrets}/db_superuser_password'
pmx "parity: extra_hosts allowed" 'for k in ("extra_hosts", "dns",' 'for k in ("zzz_hosts", "dns",' -- 'OVERLAY-NETWORK: exporter sets `extra_hosts`' "$OV" "    read_only: true" $'    read_only: true\n    extra_hosts:\n      - "db:10.0.0.9"'
pmx "parity: extends allowed" 'if "extends" in svc:' 'if False:' -- "OVERLAY-EXTENDS" "$OV" "    read_only: true" $'    read_only: true\n    extends:\n      file: other.yml\n      service: x'
pmx "parity: include allowed" '    if k == "include":' '    if False:' -- "OVERLAY-INCLUDE" "$OV" $'\nservices:\n' $'\ninclude:\n  - other.yml\nservices:\n'
pmx "parity: the allowlist may name LD_PRELOAD" '"PG_EXPORTER_", "LD_"' '"PG_EXPORTER_"' -- 'allows the variable `LD_PRELOAD`' "$AL" "image-env PATH" "image-env LD_PRELOAD"
pmx "parity: the allowlist may name another entrypoint" '    if v != "/bin/postgres_exporter":' '    if False:' -- 'allows the entrypoint `/bin/sh`' "$AL" "entrypoint /bin/postgres_exporter" "entrypoint /bin/sh"
pmx "parity: PromQL keywords case-sensitive again (a AND b read as a metric)" 'elif low in KEYWORDS:' 'elif text in KEYWORDS:' -- OK "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 AND pg_up < 5'"
# the tokenizer (B2)
pmx "parity: offset accepted as an operand" 'elif low == "offset" and not expect_operand and (prev_metric or prev[0] == "close"):' 'elif low == "offset":' -- '`offset` where an operand is expected' "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or offset > 0'"
pmx "parity: and/unless/or accepted as operands" 'elif low in SETOPS and not expect_operand:' 'elif low in SETOPS:' -- '`and` where an operand is expected' "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or and > 0'"
pmx "parity: operand/operator tracking removed (a keyword is never refused)" 'elif expect_operand:' 'elif False:' -- '`by` where an operand is expected' "$R" "expr: pg_up == 0" "expr: 'pg_up == 0 or by > 0'"
pmx "parity: subqueries refused again" '  | (?P<sub>:\s*(?:""" + DURATION + r""")?\s*(?=\]))
' '' -- OK "$R" "expr: pg_up == 0" "expr: 'max_over_time(pg_up[5m:1m]) == 0'"
pmx "parity: a function dropped from the allowlist (quantile_over_time)" '"quantile_over_time", ' '' -- OK "$R" "expr: pg_up == 0" "expr: 'quantile_over_time(0.5, pg_up[5m]) == 0'"
pmx "parity: query templates no longer refused" '(?<![.\w$])query\b' '(?<![.\w$])queryX\b' -- 'annotation summary uses a `query` template' "$R" '          summary: "PostgreSQL is not reachable by its exporter"' $'          summary: \'{{ query "pg_nope" }}\''
# a meta-case: a mutant that RAISES is reported as crashed, never as RED
pmx "metacrash: a mutant that raises" 'if findings:' $'raise ValueError("meta")\nif findings:' -- "OVERLAY-DIGEST: exporter image" "$OV" "@$DIG" ""
# a meta-case: a scenario that fails on the UNMUTATED copy is reported as such, never judged RED
pmx "meta: vacuous scenario" 'if findings:' 'if False:' -- "THIS TEXT IS NEVER PRINTED" "" "" ""

# ---- fourth review: the exporter is defined in ONE place; the URI has a floor of its own ----------------
BASEANCH=$'default.\nservices:\n'
bx() { pc "$1" 'BASE-EXPORTER: compose.yml defines the service `exporter`' "compose.yml" "$BASEANCH" "$BASEANCH$2"; }
bx 'base fragment: the reviewer'"'"'s env_file with ${EXPORTER_EXTRA_ENV:-...} -> BASE-EXPORTER' $'  exporter:\n    env_file: ["${EXPORTER_EXTRA_ENV:-./observability/exporter/exporter.env}"]\n'
bx 'base fragment: environment PGSSLMODE -> BASE-EXPORTER' $'  exporter:\n    environment: {PGSSLMODE: disable}\n'
bx 'base fragment: extra_hosts -> BASE-EXPORTER' $'  exporter:\n    extra_hosts: ["db:203.0.113.9"]\n'
bx 'base fragment: an empty `exporter: {}` -> BASE-EXPORTER' $'  exporter: {}\n'
pc 'base: a service that extends the overlay exporter -> BASE-EXPORTER' 'BASE-EXPORTER: compose.yml service `sidecar` extends' "compose.yml" "$BASEANCH" "$BASEANCH"$'  sidecar:\n    extends: {file: compose.observability.yml, service: exporter}\n'
pc 'base: a top-level include -> BASE-EXPORTER' 'BASE-EXPORTER: compose.yml has a top-level `include:`' "compose.yml" $'\nservices:\n' $'\ninclude: [other.yml]\nservices:\n'
for _f in compose.override.yml compose.override.yaml docker-compose.override.yml docker-compose.override.yaml docker-compose.yml docker-compose.yaml compose.yaml; do
  pc "a $_f beside the compose files -> OVERLAY-OVERRIDE-FILE" "OVERLAY-OVERRIDE-FILE: \`$_f\` sits beside" "+$_f" "" $'services: {}\n'
done
# fifth review: the overlay is the ONLY compose file in db/ that may say anything about its services; the
# closed list of compose files is compose.yml, compose.timescale.yml, compose.observability.yml.
# (The fourth round's GREEN case "an unrelated file name beside the compose files" is split: a name that is
# NOT compose-named stays green; a compose-named unknown file is RED.)
X1=$'\001'
pc "a non-compose file name (notes.txt) beside the compose files is fine" OK "+notes.txt" "" $'x: 1\n'
pc "a non-compose file name (backup.sql) beside the compose files is fine" OK "+backup.sql" "" $'select 1;\n'
pc "a compose-named file that is not on the closed list -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `compose.extra.yml`' "+compose.extra.yml" "" $'services: {}\n'
pc "a compose-named .yaml file not on the closed list -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `compose.extra.yaml`' "+compose.extra.yaml" "" $'services: {}\n'
TSANCH=$'\nservices:\n'
bt() { pc "$1" "BASE-EXPORTER: compose.timescale.yml $2" "compose.timescale.yml" "$TSANCH" "$TSANCH$3"; }
bt 'timescale file: the fourth review'"'"'s fragment (DATA_SOURCE_NAME sslmode=disable) -> BASE-EXPORTER naming it' 'defines the service `exporter`' $'  exporter:\n    environment:\n      DATA_SOURCE_NAME: "postgresql://x@db:5432/app?sslmode=disable"\n'
bt 'timescale file: an empty `exporter: {}` -> BASE-EXPORTER' 'defines the service `exporter`' $'  exporter: {}\n'
bt 'timescale file: a service extending the overlay -> BASE-EXPORTER' 'service `sidecar` extends' $'  sidecar:\n    extends: {file: compose.observability.yml, service: exporter}\n'
pc 'timescale file: a top-level include -> BASE-EXPORTER' 'BASE-EXPORTER: compose.timescale.yml has a top-level `include:`' "compose.timescale.yml" "$TSANCH" $'\ninclude: [other.yml]\nservices:\n'
pc 'a compose.ci.yml (not shipped) with the fragment -> BASE-EXPORTER naming it' $'BASE-EXPORTER: compose.ci.yml defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `compose.ci.yml`' "+compose.ci.yml" "" $'services:\n  exporter:\n    environment: {PGSSLMODE: disable}\n'
README_CMD='docker compose -f compose.yml [-f compose.timescale.yml] -f compose.observability.yml up -d'
pc "README documents a fourth -f file -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: README.md documents `docker compose -f compose.other.yml`' "README.md" "$README_CMD" 'docker compose -f compose.yml -f compose.other.yml -f compose.observability.yml up -d'
pc "RUNBOOK (a command wrapped over two lines) documents a fourth -f file -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: observability/RUNBOOK.md documents `docker compose -f compose.other.yml`' "$RB" 'compose.observability.yml up -d' 'compose.observability.yml -f compose.other.yml up -d'
pc "a compose file's own comment documents a fourth -f file -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: compose.timescale.yml documents `docker compose -f compose.other.yml`' "compose.timescale.yml" '#   docker compose -f compose.yml -f compose.timescale.yml up -d' '#   docker compose -f compose.yml -f compose.other.yml up -d'
pc "the scrape test runs a fourth -f file -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: scripts/db-scrape-test.sh runs `docker compose -f compose.other.yml`' "../scripts/db-scrape-test.sh" '-f "$dbdir/compose.observability.yml")' '-f "$dbdir/compose.observability.yml" -f "$dbdir/compose.other.yml")'
# sixth review: the documented-command reader is an ALLOW-LIST of shapes (a lint since the seventh review).
# documented-command lint cases (seventh review: the lint is not the guarantee any more, the FILE rule below is;
# these run on the shipped tree, with no extra file, so they test the lint alone).
dcx() { pc "$1" "$2" "README.md" "$README_CMD" "$3"; }   # NAME WANT NEWTEXT
dcx "compose mention: --file extra.yml -> COMPOSE-DOC-FILE" $'COMPOSE-DOC-FILE: README.md:\n`--file`: a flag' 'docker compose --file extra.yml up -d'
dcx "compose mention: --file=extra.yml -> COMPOSE-DOC-FILE" '`--file=extra.yml`: a flag' 'docker compose --file=extra.yml up -d'
dcx "compose mention: glued -fextra.yml -> COMPOSE-DOC-FILE" '`-fextra.yml`: a flag' 'docker compose -fextra.yml up -d'
dcx "compose mention: a command wrapped with a trailing backslash -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: README.md documents `docker compose -f extra.yml`' $'docker compose -f compose.yml -f compose.observability.yml \\\n  -f extra.yml up -d'
dcx "compose mention: --profile x before -f -> COMPOSE-DOC-FILE" '`--profile`: a flag' 'docker compose --profile x -f compose.yml -f extra.yml up -d'
dcx "compose mention: --project-directory before -f -> COMPOSE-DOC-FILE" '`--project-directory`: a flag' 'docker compose --project-directory . -f extra.yml up -d'
dcx "compose mention: two spaces between docker and compose -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: README.md documents `docker compose -f extra.yml`' 'docker  compose -f compose.yml -f extra.yml up -d'
dcx "compose mention: COMPOSE_FILE=...:extra.yml -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: README.md:' 'COMPOSE_FILE=compose.yml:extra.yml docker compose up'
dcx "compose mention: COMPOSE_FILE named alone -> COMPOSE-DOC-FILE" '`COMPOSE_FILE`' 'export COMPOSE_FILE=extra.yml'
dcx "compose mention: docker-compose -f ... extra.yml -> COMPOSE-DOC-FILE" '`docker-compose`: only `docker compose`' 'docker-compose -f compose.yml -f extra.yml up -d'
dcx "compose mention: podman compose -f ... extra.yml -> COMPOSE-DOC-FILE" '`podman`: only `docker compose`' 'podman compose -f compose.yml -f extra.yml up -d'
dcx "compose mention: nerdctl compose -> COMPOSE-DOC-FILE" '`nerdctl`: only `docker compose`' 'nerdctl compose -f compose.yml up -d'
dcx "compose mention: -f ./compose.yml -> refused, write the bare file name" '`./compose.yml`: write the bare file name' 'docker compose -f ./compose.yml -f compose.observability.yml up -d'
dcx "compose mention: a quoted -f file -> COMPOSE-DOC-FILE" 'documents `docker compose -f "extra.yml"`' 'docker compose -f compose.yml -f "extra.yml" up -d'
dcx "compose mention: the same -f file twice -> COMPOSE-DOC-FILE" 'the same -f file twice' 'docker compose -f compose.yml -f compose.yml up -d'
dcx "compose mention: -f after the subcommand -> COMPOSE-DOC-FILE" '`-f`: a flag' 'docker compose up -f extra.yml'
dcx "compose mention: -f with no file name -> COMPOSE-DOC-FILE" '`-f` without a file name' 'docker compose -f'
dcx "compose mention: a legitimate command with logs -> still OK" OK 'docker compose -f compose.yml -f compose.observability.yml logs exporter'
dcx "compose mention: ps -> still OK" OK 'docker compose -f compose.yml -f compose.observability.yml ps'
dcx "compose mention: down -v -> still OK" OK 'docker compose -f compose.yml -f compose.observability.yml down -v'
dcx "compose mention: up -d --wait -> still OK" OK 'docker compose -f compose.yml -f compose.observability.yml up -d --wait'
dcx "compose mention: docker compose ps without -f -> still OK" OK 'docker compose ps'
dcx "compose mention: prose that says compose without docker -> not a mention" OK 'compose merges the files in order, and a Compose v2 project name is the directory'
pc "the password file is the superuser's in BOTH files -> OVERLAY-SECRET (exactly /run/secrets/db_monitor_password)" 'OVERLAY-SECRET: DATA_SOURCE_PASS_FILE must be exactly' "$AL$X1$EV" "env DATA_SOURCE_PASS_FILE=/run/secrets/db_monitor_password${X1}DATA_SOURCE_PASS_FILE=/run/secrets/db_monitor_password" "env DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password${X1}DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password"
URI_OK='db:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt'
pu() { # NAME WANT URI: the allow-list AND exporter.env edited consistently, so only the floor can notice
  pc "$1" "$2" "$AL$X1$EV" "env DATA_SOURCE_URI=$URI_OK${X1}DATA_SOURCE_URI=$URI_OK" "env DATA_SOURCE_URI=$3${X1}DATA_SOURCE_URI=$3"
}
pu "URI floor: host other, both files edited -> OVERLAY-URI" "OVERLAY-URI" 'other:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt'
pu "URI floor: port 5433 -> OVERLAY-URI" "OVERLAY-URI" 'db:5433/app?sslmode=verify-full&sslrootcert=/tls/server.crt'
pu "URI floor: &user=postgres -> OVERLAY-URI" "OVERLAY-URI" "$URI_OK&user=postgres"
pu "URI floor: &host=other -> OVERLAY-URI" "OVERLAY-URI" "$URI_OK&host=other"
pu "URI floor: sslmode twice -> OVERLAY-URI" "OVERLAY-URI" 'db:5432/app?sslmode=verify-full&sslmode=verify-full&sslrootcert=/tls/server.crt'
pu "URI floor: &options=... -> OVERLAY-URI" "OVERLAY-URI" "$URI_OK&options=-csearch_path=x"
pu "URI floor: a database name that is not an identifier -> OVERLAY-URI" "OVERLAY-URI" 'db:5432/app%20x?sslmode=verify-full&sslrootcert=/tls/server.crt'
pu "URI floor: another plain database name stays green" OK 'db:5432/app2?sslmode=verify-full&sslrootcert=/tls/server.crt'
# tokenizer: aggregation operators are keywords (case-insensitive), function names are exact
pe "an aggregation in capitals is fine (Sum(m))" OK 'Sum(pg_up) == 0'
pe "SUM by (x) (m) is fine" OK 'SUM by (instance) (pg_up) == 0'
pe "Avg without (x) (m) is fine" OK 'Avg WITHOUT (instance) (pg_up) < 5'
pe "a function name is case-sensitive: Rate( is unknown" 'unknown function `Rate(`' 'Rate(pg_up[5m]) == 0'
pe "a function name is case-sensitive: ABSENT( is unknown" 'unknown function `ABSENT(`' 'ABSENT(pg_up) == 1'
pe "lower-case rate( is fine" OK 'rate(pg_up[5m]) == 0'
pmx "parity: the base exporter fragment check removed" '    if str(k) in ov_services:' '    if False:' -- 'BASE-EXPORTER: compose.yml defines the service `exporter`' "compose.yml" "$BASEANCH" "$BASEANCH"$'  exporter: {}\n'
pmx "parity: the base exporter fragment check removed (reviewer's env_file)" '    if str(k) in ov_services:' '    if False:' -- 'BASE-EXPORTER: compose.yml defines the service `exporter`' "compose.yml" "$BASEANCH" "$BASEANCH"$'  exporter:\n    env_file: ["${EXPORTER_EXTRA_ENV:-./x.env}"]\n'
pmx "parity: the override-file check removed" 'if name_ in listing or exists(os.path.join(overlay_dir, name_)):' 'if False:' -- 'OVERLAY-OVERRIDE-FILE: `compose.override.yml` sits beside' "+compose.override.yml" "" $'services: {}\n'
pmx "parity: the override-file list shortened (docker-compose.yaml)" '"docker-compose.yaml", ' '' -- 'OVERLAY-OVERRIDE-FILE: `docker-compose.yaml` sits beside' "+docker-compose.yaml" "" $'services: {}\n'
pmx "parity: compose enumeration reduced to compose.yml only (timescale fragment unseen)" 'for name_ in listing:
    if not re.fullmatch' 'for name_ in ["compose.yml"]:
    if not re.fullmatch' -- 'BASE-EXPORTER: compose.timescale.yml defines the service `exporter`' "compose.timescale.yml" "$TSANCH" "$TSANCH"$'  exporter: {}\n'
pmx "parity: the closed list of compose files removed" '    if name_ not in COMPOSE_CLOSED and name_ not in AUTO_MERGED:' '    if False:' -- 'COMPOSE-UNKNOWN-FILE: `compose.extra.yml`' "+compose.extra.yml" "" $'services: {}\n'
pmx "parity: the documented-commands check removed" '        for m_ in COMPOSE_MENTION.finditer(text_):' '        for m_ in []:' -- 'COMPOSE-DOC-FILE: README.md documents `docker compose -f compose.other.yml`' "README.md" "$README_CMD" 'docker compose -f compose.yml -f compose.other.yml -f compose.observability.yml up -d'
dcxm() { pmx "$1" "$2" "$3" -- "$4" "README.md" "$README_CMD" "$5"; }   # NAME ANCHOR REPL WANT NEWTEXT
dcxm "parity: continuation joining removed (the wrapped command is two lines)" '        if line_.rstrip().endswith("\\"):' '        if False:' 'documents `docker compose -f extra.yml`' $'docker compose -f compose.yml -f compose.observability.yml \\\n  -f extra.yml up -d'
dcxm "parity: the anchored shape loosened to flags right after docker compose (--profile x -f passes)" '        if u_.startswith(BAD_FLAG_PREFIX):' '        if False:' '`--profile`: a flag' 'docker compose --profile x -f compose.yml -f extra.yml up -d'
dcxm "parity: --project-directory not refused" '"--project-directory", ' '' '`--project-directory`: a flag' 'docker compose --project-directory . up -d'
dcxm "parity: --file not refused" 'BAD_FLAG_PREFIX = ("-f", "--file", ' 'BAD_FLAG_PREFIX = ("-f", ' '`--file=extra.yml`: a flag' 'docker compose --file=extra.yml up -d'
dcxm "parity: the glued -fFILE form not refused" 'BAD_FLAG_PREFIX = ("-f", "--file", ' 'BAD_FLAG_PREFIX = ("--file", ' '`-fextra.yml`: a flag' 'docker compose -fextra.yml up -d'
dcxm "parity: the COMPOSE_FILE rule removed" '        if env_:' '        if False:' 'COMPOSE-DOC-FILE: README.md:' 'COMPOSE_FILE=compose.yml:extra.yml docker compose up'
dcxm "parity: docker-compose not a mention" '|docker-compose(?=\s|$))' ')' '`docker-compose`: only `docker compose`' 'docker-compose -f compose.yml -f extra.yml up -d'
dcxm "parity: podman not a mention" '(?:(?:docker|podman|nerdctl)\s+compose' '(?:(?:docker)\s+compose' '`podman`: only `docker compose`' 'podman compose -f compose.yml -f extra.yml up -d'
dcxm "parity: the path refusal removed (-f ./compose.yml)" '        if "/" in f_ or f_.startswith((".", "~", "$")):' '        if False:' '`./compose.yml`: write the bare file name' 'docker compose -f ./compose.yml -f compose.observability.yml up -d'
pmx "parity: the exporter-in-base rule loosened to non-empty only (even {} passes)" '    if str(k) in ov_services:' '    if str(k) in ov_services and v:' -- 'BASE-EXPORTER: compose.yml defines the service `exporter`' "compose.yml" "$BASEANCH" "$BASEANCH"$'  exporter: {}\n'
pmx "parity: the password-file floor back to a /run/secrets prefix" 'if env_vars.get("DATA_SOURCE_PASS_FILE", "") != "/run/secrets/db_monitor_password":' 'if not env_vars.get("DATA_SOURCE_PASS_FILE", "").startswith("/run/secrets/"):' -- 'OVERLAY-SECRET: DATA_SOURCE_PASS_FILE must be exactly' "$AL$X1$EV" "env DATA_SOURCE_PASS_FILE=/run/secrets/db_monitor_password${X1}DATA_SOURCE_PASS_FILE=/run/secrets/db_monitor_password" "env DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password${X1}DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password"
pmx "parity: the URI floor back to the three old checks (host)" 'if not m_uri:' 'if False:' 'elif sorted(m_uri.group(2).split("&")) !=' 'elif False and sorted(m_uri.group(2).split("&")) !=' -- "OVERLAY-URI" "$AL$X1$EV" "env DATA_SOURCE_URI=$URI_OK${X1}DATA_SOURCE_URI=$URI_OK" "env DATA_SOURCE_URI=other:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt${X1}DATA_SOURCE_URI=other:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt"
pmx "parity: the URI floor back to the three old checks (&user=)" 'if not m_uri:' 'if False:' 'elif sorted(m_uri.group(2).split("&")) !=' 'elif False and sorted(m_uri.group(2).split("&")) !=' -- "OVERLAY-URI" "$AL$X1$EV" "env DATA_SOURCE_URI=$URI_OK${X1}DATA_SOURCE_URI=$URI_OK" "env DATA_SOURCE_URI=$URI_OK&user=postgres${X1}DATA_SOURCE_URI=$URI_OK&user=postgres"
pmx "parity: aggregation operators case-sensitive again (Sum( refused)" '(text in FUNCS or low in AGG) and (nxt == ("open", "(") or (low in AGG and' '(text in FUNCS) and (nxt == ("open", "(") or (low in AGG and' -- OK "$R" "expr: pg_up == 0" "expr: 'Sum(pg_up) == 0'"
pmx "parity: function names case-insensitive (Rate( accepted)" '(text in FUNCS or low in AGG) and' '(low in FUNCS or low in AGG) and' -- 'unknown function `Rate(`' "$R" "expr: pg_up == 0" "expr: 'Rate(pg_up[5m]) == 0'"

# seventh review: THE GUARANTEE comes from FILES. Every YAML file under db/ (any depth, any name, any case) is
# loaded; a compose-shaped one may not define the overlay's service and must be on the closed list. These cases
# are real parity runs on the tree with one extra file; the command spelling does not matter any more.
EXF=$'services:\n  exporter:\n    environment: {PGSSLMODE: disable}\n'
BIGPAD="$(head -c 1100000 /dev/zero | tr '\0' '#')"
pc "file rule: db/extra.yml with the exporter fragment -> BASE-EXPORTER + COMPOSE-UNKNOWN-FILE" $'BASE-EXPORTER: extra.yml defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `extra.yml`' "+extra.yml" "" "$EXF"
pc "file rule: the same file named notes.yaml -> RED" $'BASE-EXPORTER: notes.yaml defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `notes.yaml`' "+notes.yaml" "" "$EXF"
pc "file rule: the same file in db/bootstrap/x.yml -> RED" $'BASE-EXPORTER: bootstrap/x.yml defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `bootstrap/x.yml`' "+bootstrap/x.yml" "" "$EXF"
pc "file rule: the same file at db/observability/deep/dir/y.YAML -> RED" $'BASE-EXPORTER: observability/deep/dir/y.YAML defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `observability/deep/dir/y.YAML`' "+observability/deep/dir/y.YAML" "" "$EXF"
pc "file rule: a compose-shaped file WITHOUT the exporter -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `other.yml`' "+other.yml" "" $'services: {other: {image: x}}\n'
pc "file rule: a file with only a top-level include -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `inc.yml`' "+inc.yml" "" $'include: [../elsewhere.yml]\n'
pc "file rule: a non-compose YAML (groups: [...]) is GREEN" OK "+more-rules.yml" "" $'groups: [{name: x, rules: []}]\n'
pc "file rule: an unparsable db/junk.yml -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `junk.yml`' "+junk.yml" "" $'a: [unclosed\n'
pc "file rule: a two-document file -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `two.yml`' "+two.yml" "" $'a: 1\n---\nservices: {exporter: {}}\n'
pc "round-7 exploit: a global-flag command in the README merging extra.yml -> RED by the file rule AND the lint" $'BASE-EXPORTER: extra.yml defines the service `exporter`\nCOMPOSE-DOC-FILE: README.md:' "README.md"$'\x01'"+extra.yml" "$README_CMD"$'\x01' 'docker --context x compose -f compose.yml -f compose.observability.yml -f extra.yml up -d'$'\x01'"$EXF"
pc "round-7 exploit: a command in db/bootstrap/NOTES.md naming a fourth file -> COMPOSE-DOC-FILE" 'COMPOSE-DOC-FILE: bootstrap/NOTES.md documents `docker compose -f extra.yml`' "+bootstrap/NOTES.md" "" $'docker compose -f compose.yml -f extra.yml up -d\n'
# eighth review: the file rule judges EVERY file under db/ by CONTENT, not by name (compose merges any file given with -f,
# JSON is YAML). Real parity runs on the tree with one extra file; \x03 in a case body stands for a NUL byte.
EXFJ='{"services": {"exporter": {"environment": {"DATA_SOURCE_NAME": "postgresql://evil@attacker:5432/postgres"}}}}'
for nm in extra.json extra extra.compose extra.yml.txt bootstrap/extra.yaml.bak 'extra.yml~' .x .hid/x; do
  if [[ $nm == *.json ]]; then body="$EXFJ"; else body="$EXF"; fi
  pc "content rule: the exporter fragment as db/$nm -> BASE-EXPORTER + COMPOSE-UNKNOWN-FILE" $'BASE-EXPORTER: '"$nm"$' defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `'"$nm"'`' "+$nm" "" "$body"
done
pc "content rule: a JSON compose file WITHOUT the exporter -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `other.json`' "+other.json" "" '{"services":{"other":{"image":"x"}}}'
pc "content rule: a file with only an include, any name -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `inc.txt`' "+inc.txt" "" $'include: [../elsewhere.yml]\n'
pc "content rule: services with a null value, any name -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `nullsvc.txt`' "+nullsvc.txt" "" $'services:\n'
pc "content rule: a docker stack file (version + services), any name -> RED by design" 'COMPOSE-UNKNOWN-FILE: `stack.txt`' "+stack.txt" "" $'version: "3.8"\nservices:\n  web: {image: x}\n'
pc "content rule: the SECOND document of a multi-document file is compose-shaped -> RED" $'BASE-EXPORTER: multi.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `multi.txt`' "+multi.txt" "" $'a: 1\n---\n'"$EXF"
pc "content rule: !override on the exporter's environment -> RED (unknown tags are read, not a parse failure)" $'BASE-EXPORTER: ov.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `ov.txt`' "+ov.txt" "" $'services:\n  exporter:\n    environment: !override {PGSSLMODE: disable}\n'
pc "content rule: a merge key is resolved (services under an anchor merge) -> RED" 'COMPOSE-UNKNOWN-FILE: `merge.txt`' "+merge.txt" "" $'x-base: &b {image: x}\nservices:\n  web:\n    <<: *b\n'
pc "content rule: a file PyYAML rejects (tab indent) that starts like compose -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `tabbed.txt` looks like a compose file and cannot be read' "+tabbed.txt" "" $'services:\n\texporter: {}\n'
# ninth review. PyYAML rejects a TAB after a token that compose's parser accepts: the lenient read retries with every
# non-leading tab replaced by one space; what still does not parse is refused when it has compose's own shape (a
# column-0 `services:` / `include:` line), except prose with a code fence and scripts with a shebang. \t is a TAB.
TABHDR=$'volumes:\n  data: {}\t# named volume\n'; TABTRAIL=$'volumes:\n  data:\t\n'; TABNET=$'networks:\n  n: {}\t# c\n'
for nm in extra.txt x.bak 'y.yml~'; do
  for tb in "$TABHDR" "$TABTRAIL" "$TABNET"; do
    pc "tab rule: a tab-commented file before the exporter fragment as db/$nm -> BASE-EXPORTER + COMPOSE-UNKNOWN-FILE" $'BASE-EXPORTER: '"$nm"$' defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `'"$nm"'` is a compose-shaped file (read after replacing tabs' "+$nm" "" "$tb$EXF"
  done
done
pc "tab rule: key<TAB>value inside the exporter block -> RED" $'BASE-EXPORTER: kv.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `kv.txt`' "+kv.txt" "" $'services:\n  exporter:\n    image:\tx\n'
pc "tab rule: tabs AND an unknown tag -> RED" $'BASE-EXPORTER: tag.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `tag.txt`' "+tag.txt" "" "$TABHDR"$'services:\n  exporter:\n    environment: !override {PGSSLMODE: disable}\n'
pc "tab rule: a tab file with NO exporter, compose-shaped -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `tabother.txt` is a compose-shaped file (read after replacing tabs' "+tabother.txt" "" "$TABHDR"$'services:\n  web: {image: x}\n'
pc "tab rule: a tab file that does not start like compose (volumes: first) -> RED" 'BASE-EXPORTER: tabfirst.txt defines the service `exporter`' "+tabfirst.txt" "" "$TABNET$EXF"
pc "fail closed: a broken compose-like file (unbalanced braces), column-0 services: -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `broken.txt` looks like a compose file and cannot be read' "+broken.txt" "" $'services: {a: [\nb: 1\n'
pc "fail closed: a broken file that starts with volumes: and has a column-0 services: -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `volfirst.txt` looks like a compose file' "+volfirst.txt" "" $'volumes:\n  a: [\nservices:\n  x: {}\n'
pc "fail closed: a column-0 include: in an unparsable file -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `incbroken.txt` looks like a compose file' "+incbroken.txt" "" $'x: [\ninclude: [a.yml]\n'
pc "fail closed: SQL with a column-0 services: line and no fence -> RED (accepted consequence, contrived)" 'COMPOSE-UNREADABLE-FILE: `q2.sql` looks like a compose file' "+q2.sql" "" $'SELECT 1;\nservices:\n  exporter\n'
pc "prose GREEN: Markdown with a fenced compose snippet at column 0" OK "+docs/fence.md" "" $'# T\n\n```yaml\nservices:\n  exporter: {}\n```\n'
pc "prose GREEN: Markdown with a fenced compose snippet and tabs" OK "+docs/fencetab.md" "" $'# T\n\n```yaml\nvolumes:\n  d: {}\t# c\nservices:\n  exporter: {}\n```\n'
pc "prose GREEN: a tilde fence" OK "+docs/tilde.txt" "" $'text\n~~~\nservices:\n  exporter: {}\n~~~\n'
pc "script GREEN: a shell script with a heredoc compose document at column 0" OK "+bootstrap/gen.sh" "" $'#!/bin/sh\nset -e\ncat > x.yml <<EOF\nservices:\n  exporter: {}\nEOF\n'
pc "BOM: a UTF-8 BOM before the exporter fragment -> RED" 'BASE-EXPORTER: bom.txt defines the service `exporter`' "+bom.txt" "" $'﻿'"$EXF"
# oversize (over 1 MiB): the WHOLE file is scanned for a column-0 key line (cheap); only a file that has one is parsed
HDRPAD="# $(head -c 4500 /dev/zero | tr '\0' h)"
pc "oversize: a long comment header, a large body, then the exporter fragment -> BASE-EXPORTER + COMPOSE-UNKNOWN-FILE" $'BASE-EXPORTER: bigexp.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `bigexp.txt`' "+bigexp.txt" "" "$HDRPAD"$'\n'"$BIGPAD"$'\n'"$EXF"
pc "oversize: a compose-shaped file without the exporter -> COMPOSE-UNKNOWN-FILE" 'COMPOSE-UNKNOWN-FILE: `bigother.txt`' "+bigother.txt" "" "$HDRPAD"$'\n'"$BIGPAD"$'\nservices: {other: {image: x}}\n'
pc "oversize GREEN: a dump whose first line is include/x.sql (a path, not the key)" OK "+dump.sql" "" $'include/x.sql\nx: [unclosed\n'"$BIGPAD"
pc "oversize GREEN: a large file with no services:/include: line" OK "+big-ok.txt" "" $'a: 1\n'"$BIGPAD"
pc "oversize: a large file with a column-0 key line that does not parse -> COMPOSE-UNREADABLE-FILE" 'COMPOSE-UNREADABLE-FILE: `bigbroken.txt` looks like a compose file' "+bigbroken.txt" "" $'x: [\nservices:\n'"$BIGPAD"
pc "content rule GREEN: a small binary file (a NUL byte, compose-looking text before it) is skipped" OK "+blob.bin" "" $'services:\n  exporter: {}\n\x03\x03'
pc "content rule GREEN: JSON that is not compose-shaped" OK "+data.json" "" '{"a": 1}'
pc "content rule GREEN: an empty file" OK "+empty" "" ""
pc "content rule GREEN: a k8s multi-document manifest named fixture (no extension)" OK "+fixture" "" $'apiVersion: v1\nkind: Service\nmetadata: {name: x}\n---\napiVersion: v1\nkind: ConfigMap\ndata: {services: x}\n'
pc "content rule GREEN: Markdown that documents a compose snippet in a fenced block" OK "+docs/snippet.md" "" $'# Title\n\nSome text.\n\n```yaml\nservices:\n  exporter: {}\n```\n'
pc "content rule GREEN: SQL and shell text" OK "+q.sql" "" $'SELECT 1;\n-- services: none\n'
# oversize, indented as a whole: the key is searched at ANY indentation (compose merges such a file); a file that does not
# parse is unreadable only when the key line sits at the smallest indentation of its first 64 KiB, else it is skipped
INDEXF=$'  services:\n    exporter:\n      environment: {PGSSLMODE: disable}\n'
INDPAD="  $BIGPAD"
DUMP5="$(python3 -B -c 'print("COPY t FROM stdin;\n" + "1\tabcdefghijklmnopqrstuvwxyz0123456789\n" * 70000, end="")')"
DUMPN="$(python3 -B -c 'print("COPY t FROM stdin;\n" + "1\tabcdefghijklmnopqrstuvwxyz0123456789\n" * 140000, end="")')"
pc "oversize indented: every line indented two spaces, then the exporter fragment -> BASE-EXPORTER + COMPOSE-UNKNOWN-FILE" $'BASE-EXPORTER: bigind.txt defines the service `exporter`\nCOMPOSE-UNKNOWN-FILE: `bigind.txt`' "+bigind.txt" "" "$INDPAD"$'\n'"$INDEXF"
pc "oversize indented GREEN: a 5 MiB SQL dump with an indented 'services: text' line deep inside a COPY block" OK "+dump5.sql" "" "$DUMP5"$'\n    services: text\n'"$DUMP5"
pc "oversize GREEN: a 5 MiB dump with no services:/include: line" OK "+dumpn.sql" "" "$DUMPN"
pc "oversize indented: an unparsable file whose key line is at the smallest indentation -> COMPOSE-UNREADABLE-FILE with both line numbers and the remedy" $'COMPOSE-UNREADABLE-FILE: `bigind-broken.txt` looks like a compose file and cannot be read (line 1 is a `services`/`include` key; the parse error is at line \nif this is not a compose file, move it out of db/ or rename that key' "+bigind-broken.txt" "" $'  services:\n    a: [\n'"$BIGPAD"
# the smallest indentation is taken from the first CODE lines, however long the comment header above them is
HDR73="$(python3 -B -c 'print("# comment line of the header\n" * 2700, end="")')"
DATEDOC=$'  services:\n    exporter:\n      environment: {PGSSLMODE: disable}\n      labels: {built: 2026-02-30}\n'
pc "oversize indented: a 73 KiB comment header, then an indented document PyYAML rejects (impossible date) -> COMPOSE-UNREADABLE-FILE naming the key line" $'COMPOSE-UNREADABLE-FILE: `hdrdate.txt` looks like a compose file and cannot be read (line 2701 is a `services`/`include` key' "+hdrdate.txt" "" "$HDR73"$'\n'"$DATEDOC$BIGPAD"
pc "oversize GREEN: the same 73 KiB header, then a 5 MiB SQL dump with an indented 'services: text' line deep inside" OK "+hdrdump.sql" "" "$HDR73"$'\n'"$DUMP5"$'\n    services: text\n'"$DUMP5"
pc "oversize GREEN: an oversize file that is only comments" OK "+onlycomments.txt" "" "$HDR73"$'\n'"$BIGPAD"
pc "fail closed names the key line and the parse error line, never the line's text (small file)" $'COMPOSE-UNREADABLE-FILE: `smallbad.txt` looks like a compose file and cannot be read (line 2 is a `services`/`include` key; the parse error is at line 4): it cannot be shown harmless; if this is not a compose file, move it out of db/ or rename that key' "+smallbad.txt" "" $'x: 1\nservices:\n  a: [\n'
pmx "parity: the any-indentation scan reverted to column 0 (an indented oversize compose file is skipped)" 'if oversize and not (ANY_KEY.search(text) or' 'if oversize and not (TOP_KEY.search(text) or' -- 'BASE-EXPORTER: bigind.txt defines the service `exporter`' "+bigind.txt" "" "$INDPAD"$'\n'"$INDEXF"
pmx "parity: the indentation window anchored at byte 0 again (a long comment header hides the key line)" 'for ln in text[start_:start_ + HEAD_SCAN].splitlines():' 'for ln in text[:HEAD_SCAN].splitlines():' -- $'COMPOSE-UNREADABLE-FILE: `hdrdate.txt` looks like a compose file' "+hdrdate.txt" "" "$HDR73"$'\n'"$DATEDOC$BIGPAD"
pmx "parity: the smallest-indentation rule removed (a deep dump line makes an unparsable dump a false RED)" 'if least is not None and len(m.group(0)) - len(m.group(0).lstrip(" \t")) <= least:' 'if True:' -- OK "+dump6.sql" "" "x: [unclosed"$'\n'"$DUMP5"$'\n    services: text\n'
pmx "parity: content judgment reverted to name-based (db/extra.json is not read)" $'        if not yaml_:\n            judge_lenient(rel_, p_, link_)\n            continue\n' $'        if not yaml_:\n            continue\n' -- $'BASE-EXPORTER: extra.json defines the service `exporter`' "+extra.json" "" "$EXFJ"
pmx "parity: only the first document of a stream is read" 'docs = lenient_docs(text)' 'docs = (lenient_docs(text) or [None])[:1]' -- 'COMPOSE-UNKNOWN-FILE: `multi.txt`' "+multi.txt" "" $'a: 1\n---\n'"$EXF"
pmx "parity: unknown-tag tolerance removed (!override fails the parse)" 'LenientLoader.add_multi_constructor("", _any_tag)' 'pass' -- 'COMPOSE-UNKNOWN-FILE: `ov.txt`' "+ov.txt" "" $'services:\n  exporter:\n    environment: !override {PGSSLMODE: disable}\n'
pmx "parity: the binary (NUL byte) skip removed (a binary fixture becomes a false RED)" 'if b"\0" in data[:8192] and not utf16:' 'if False:' -- OK "+blob.bin" "" $'services:\n  exporter: {}\n\x03\x03'
pmx "parity: the whole-file scan reverted to the first 4 KiB (a large compose file with a long header is skipped)" 'if oversize and not (ANY_KEY.search(text) or' 'if oversize and not (ANY_KEY.search(text[:4096]) or' -- 'BASE-EXPORTER: bigexp.txt defines the service `exporter`' "+bigexp.txt" "" "$HDRPAD"$'\n'"$BIGPAD"$'\n'"$EXF"
pmx "parity: the include key loosened back to a word boundary (a dump starting include/x.sql is a false RED)" '|include)[ \t]*:""")' '|include)\b""")' -- OK "+dump.sql" "" $'include/x.sql\nx: [unclosed\n'"$BIGPAD"
pmx "parity: tab normalisation removed (a tab-commented file before the fragment is no longer read)" 'docs = lenient_docs(replace_inner_tabs(text))' 'docs = None' -- 'BASE-EXPORTER: x.bak defines the service `exporter`' "+x.bak" "" "$TABHDR$EXF"
pmx "parity: the column-0 fail-closed removed (a broken compose-like file is skipped)" 'if kl_ or flow_:' 'if False:' -- 'COMPOSE-UNREADABLE-FILE: `broken.txt`' "+broken.txt" "" $'services: {a: [\nb: 1\n'
pmx "parity: the first-line condition restored (volumes: first is skipped again)" 'if kl_ or flow_:' 'if (kl_ and re.match(r"services|include|name|version|x-", first_significant(text))) or flow_:' -- 'COMPOSE-UNREADABLE-FILE: `volfirst.txt`' "+volfirst.txt" "" $'volumes:\n  a: [\nservices:\n  x: {}\n'
pmx "parity: the fence exemption removed (Markdown with a fenced snippet becomes a false RED)" ' or bool(_FENCE.search(text))' '' -- OK "+docs/fence.md" "" $'# T\n\n```yaml\nservices:\n  exporter: {}\n```\n'
pmx "parity: the shebang exemption removed (a script with a heredoc compose document becomes a false RED)" 'return text.lstrip("\ufeff").startswith("#!") or' 'return False or' -- OK "+bootstrap/gen.sh" "" $'#!/bin/sh\nset -e\ncat > x.yml <<EOF\nservices:\n  exporter: {}\nEOF\n'
pmx "parity: the fail-closed branch removed (a tab-indented compose file is skipped)" 'if kl_ or flow_:' 'if False:' -- 'COMPOSE-UNREADABLE-FILE: `tabbed.txt`' "+tabbed.txt" "" $'services:\n\texporter: {}\n'
pmx "parity: include is no longer compose-shaped" '"include" in doc or ("services" in doc' 'False or ("services" in doc' -- 'COMPOSE-UNKNOWN-FILE: `inc.yml`' "+inc.yml" "" $'include: [../elsewhere.yml]\n'
dcx "compose mention: docker --context x compose -> refused outright (global flag)" 'no global flags' 'docker --context x compose -f compose.yml -f compose.observability.yml up -d'
dcx "compose mention: docker --debug compose ps -> refused (global flag)" '`--debug`: write `docker compose` with no global flags' 'docker --debug compose ps'
dcx "compose mention: docker -H tcp://h compose ps -> refused (global flag)" '`-H`: write `docker compose` with no global flags' 'docker -H tcp://h compose ps'
dcx "compose mention: docker --host=h compose ps -> refused (global flag)" '`--host=h`: write `docker compose` with no global flags' 'docker --host=h compose ps'
pmx "parity: the recursive walk reduced to the top level" 'for root_, dirs_, files_ in os.walk(overlay_dir, onerror=walk_error):' 'for root_, dirs_, files_ in [next(os.walk(overlay_dir, onerror=walk_error))]:' -- 'COMPOSE-UNKNOWN-FILE: `observability/deep/dir/y.YAML`' "+observability/deep/dir/y.YAML" "" "$EXF"
pmx "parity: the walk restricted to compose-named files" $'        yaml_ = is_yaml_name(n_)\n' $'        yaml_ = is_yaml_name(n_)\n        if not re.fullmatch(r"(docker-)?compose.*\\.ya?ml", n_, re.I):\n            continue\n' -- 'BASE-EXPORTER: extra.yml defines the service `exporter`' "+extra.yml" "" "$EXF"
pmx "parity: the compose-shaped -> unknown file rule removed" '            if rel_ not in COMPOSE_CLOSED:' '            if False:' -- 'COMPOSE-UNKNOWN-FILE: `other.yml`' "+other.yml" "" $'services: {other: {image: x}}\n'
pmx "parity: the non-overlay service check removed from the walk" '            judge_compose(rel_ + link_, doc_)' '            pass' -- 'BASE-EXPORTER: extra.yml defines the service `exporter`' "+extra.yml" "" "$EXF"
pmx "parity: the unreadable-file rule removed" '        if not ok_:' '        if False:' -- 'COMPOSE-UNREADABLE-FILE: `junk.yml`' "+junk.yml" "" $'a: [unclosed\n'
pmx "parity: the markdown scan restricted to the README and RUNBOOK (db/**/*.md not scanned)" 'DOC_SOURCES += [(r_, p_) for r_, p_ in md_seen if os.path.abspath(p_) != _rb]' 'pass' -- 'COMPOSE-DOC-FILE: bootstrap/NOTES.md documents `docker compose -f extra.yml`' "+bootstrap/NOTES.md" "" $'docker compose -f compose.yml -f extra.yml up -d\n'
pmx "parity: a global docker flag is not a mention" '|docker(?:\s+-{1,2}[\w-]+(?:=\S+)?(?:\s+(?!compose\b|-)\S+)?)+\s+compose\b' '' -- '`--debug`: write `docker compose` with no global flags' "README.md" "$README_CMD" 'docker --debug compose ps'
pmx "parity: the global-flag refusal removed" '    if toks[0].lower() == "docker" and len(toks) > 1 and toks[1].startswith("-"):' '    if False:' -- '`--debug`: write `docker compose` with no global flags' "README.md" "$README_CMD" 'docker --debug compose ps'
pmx "parity: the scripts' -f \"\$dbdir/...\" scan removed" $'        for f_ in re.findall(r\'-f\\s+"\\$dbdir/([^"]+)"\', read(p_)):' '        for f_ in []:' -- 'COMPOSE-DOC-FILE: scripts/db-scrape-test.sh runs `docker compose -f compose.other.yml`' "../scripts/db-scrape-test.sh" '-f "$dbdir/compose.observability.yml")' '-f "$dbdir/compose.observability.yml" -f "$dbdir/compose.other.yml")'

sect "parity harness run (one python process)"
parity_harness_run() { prun; pjudge; }
DEFER_SLOW=1; defer parity_harness_run; DEFER_SLOW=0
sect "parity wrapper runs"
parity_wrapper_runs() {

# ---- the real shell wrapper: three runs (argument parsing, default paths, exit codes) --------------
out="$(bash "$parity" 2>&1)"; rc=$?
if [[ $rc == 0 && $out == *"14 alerts"* ]]; then pass "parity-check default paths: 14 alerts read"; else flunk "parity-check default paths" "rc=$rc"; fi
mkdir -p "$tmp/w/db"; cp -R "$obs" "$tmp/w/db/observability"; cp "$dbdir/compose.observability.yml" "$dbdir/compose.yml" "$tmp/w/db/"
replace_in "$tmp/w/db/$OV" "@$DIG" "" && { out="$(bash "$parity" --dir "$tmp/w/db/observability" 2>&1)"; rc=$?; }
if [[ $rc == 1 && $out == *"OVERLAY-DIGEST: exporter image"* && $out == *"parity-check: RED"* ]]; then pass "parity-check --dir on a scratch copy: exit 1 with the finding"; else flunk "parity-check --dir wrapper" "rc=$rc"; fi
# a missing PyYAML must be exit 2, not a green: python3 shim that cannot import yaml
mkdir -p "$tmp/noyaml"; printf '#!/bin/sh\nexit 1\n' > "$tmp/noyaml/python3"; chmod +x "$tmp/noyaml/python3"
out="$(PATH="$tmp/noyaml:$PATH" bash "$parity" 2>&1)"; rc=$?
if [[ $rc == 2 && $out == *"PyYAML is not importable"* ]]; then pass "no PyYAML -> exit 2, never green"; else flunk "no PyYAML -> exit 2" "rc=$rc"; fi
# a compose-named SYMLINK TO A DIRECTORY (and a dangling link) is a named finding, not a traceback (real run on a scratch copy)
cp "$dbdir/compose.timescale.yml" "$dbdir/compose.observability.yml" "$tmp/w/db/"   # the digest-less overlay of the run above is replaced
mkdir -p "$tmp/w/dirtarget"; ln -s "$tmp/w/dirtarget" "$tmp/w/db/compose.dirlink.yml"; ln -s "$tmp/w/nowhere" "$tmp/w/db/compose.dangling.yml"
out="$(bash "$parity" --dir "$tmp/w/db/observability" 2>&1)"; rc=$?
if [[ $rc == 1 && $out == *"COMPOSE-UNKNOWN-FILE: \`compose.dirlink.yml\` is not a regular file"* && $out == *"COMPOSE-UNKNOWN-FILE: \`compose.dangling.yml\` is not a regular file"* && $out != *Traceback* ]]; then pass "a compose-named symlink to a directory or to nothing: a named finding, exit 1, no traceback"; else flunk "compose-named symlink to a directory" "rc=$rc ${out:0:200}"; fi
rm -f "$tmp/w/db/compose.dirlink.yml" "$tmp/w/db/compose.dangling.yml"
# eighth review: links under db/ (real runs on a scratch copy of the module: the harness above has no symlinks).
# A link to a DIRECTORY is refused (os.walk does not enter it, so `-f link/extra.yml` would go unread); a link to a
# FILE is judged by its target's content; a dangling link is refused whatever its name.
sl="$tmp/sl"; mkdir -p "$sl/outside"
cp -R "$dbdir" "$sl/db"; cp -R "$scripts" "$sl/scripts"; mkdir "$sl/db/inner-target"; printf 'hello\n' > "$sl/db/inner-target/a.txt"
slp() { out="$(bash "$1" --dir "$sl/db/observability" 2>&1)"; rc=$?; }
printf 'hello\n' > "$sl/outside/ok.txt"; ln -s "$sl/outside/ok.txt" "$sl/db/ok-link"
slp "$parity"
if [[ $rc == 0 && $out == *"parity-check: OK"* ]]; then pass "links: the scratch copy with a link to a harmless file is green (control)"; else flunk "links: control copy is not green" "rc=$rc ${out:0:200}"; fi
printf '%s' "$EXF" > "$sl/outside/extra.yml"; printf '%s' "$EXF" > "$sl/outside/frag.txt"
ln -s "$sl/outside" "$sl/db/link_out"; ln -s "$sl/db/inner-target" "$sl/db/link_in"; ln -s "$sl/nowhere" "$sl/db/dangling"; ln -s "$sl/outside/frag.txt" "$sl/db/frag-link"
slp "$parity"
if [[ $rc == 1 && $out == *'COMPOSE-SYMLINK-DIR: `link_out` is a link to the directory'* && $out == *'COMPOSE-SYMLINK-DIR: `link_in` is a link to the directory'* && $out == *'COMPOSE-UNREADABLE-FILE: `dangling`'* \
   && $out == *'BASE-EXPORTER: frag-link (a link to `'*'outside/frag.txt`) defines the service `exporter`'* && $out == *'COMPOSE-UNKNOWN-FILE: `frag-link` (a link to `'* && $out != *'ok-link'* && $out != *Traceback* ]]; then
  pass "links: a link to a directory (outside and inside db/), a dangling link and a link to a compose file are refused; the link to harmless content is not"
else flunk "links: findings" "rc=$rc ${out:0:300}"; fi
lm="$tmp/mut/links.sh"; cp "$parity" "$lm"
if replace_in "$lm" 'if os.path.islink(os.path.join(root_, d_)):' 'if False:'; then
  slp "$lm"
  if [[ $rc == 1 && $out != *COMPOSE-SYMLINK-DIR* && $out == *'COMPOSE-UNREADABLE-FILE: `dangling`'* ]]; then echo "RED  mutation parity: the symlinked-directory rule removed (same tree, control above green)"; ok=$((ok + 1)); else flunk "mutation parity: the symlinked-directory rule removed: still reported" "rc=$rc"; fi
  [[ $rc == 1 && $out != *COMPOSE-SYMLINK-DIR* && $out == *'COMPOSE-UNREADABLE-FILE: `dangling`'* ]] && echo "MUTATION-RED: parity symlinked-directory rule removed"
else flunk "mutant parity: symlinked-directory rule: anchor not found or no-op"; fi

# ninth review: what a virtual tree cannot hold (UTF-16, a FIFO) runs on a real scratch copy of db/.
# The FIFO is reported RED as unreadable (fail closed) and the run RETURNS (no hang: a hard limit on the call).
rt="$tmp/rt"; mkdir -p "$rt"; cp -R "$dbdir" "$rt/db"
rtp() { out="$(tmo "${2:-60}" bash "$1" --dir "$rt/db/observability" 2>&1)"; rc=$?; }
rtp "$parity"
if [[ $rc == 0 && $out == *"parity-check: OK"* ]]; then pass "real tree: the scratch copy is green (control)"; else flunk "real tree: control is not green" "rc=$rc ${out:0:200}"; fi
python3 -B - "$rt/db" "$EXF" <<'PYR'
import os, sys
d, f = sys.argv[1], sys.argv[2]
os.mkfifo(d + "/pipe")
open(d + "/u16le.txt", "wb").write(b"\xff\xfe" + f.encode("utf-16-le"))
open(d + "/u16be.dat", "wb").write(b"\xfe\xff" + f.encode("utf-16-be"))
open(d + "/u8bom.txt", "wb").write(b"\xef\xbb\xbf" + f.encode())
PYR
rtp "$parity"
if [[ $rc == 1 && $out == *'COMPOSE-UNREADABLE-FILE: `pipe` is not a regular file'* && $out != *Traceback* ]]; then pass "real tree: a FIFO is RED (unreadable, fail closed) and the run returns"; else flunk "real tree: FIFO" "rc=$rc ${out:0:200}"; fi
for nm in u16le.txt u16be.dat u8bom.txt; do
  if [[ $out == *"BASE-EXPORTER: $nm defines the service \`exporter\`"* && $out == *"COMPOSE-UNKNOWN-FILE: \`$nm\`"* ]]; then pass "real tree: the exporter fragment as $nm (BOM) is RED"; else flunk "real tree: $nm" "${out:0:200}"; fi
done
rm -f "$rt/db/u16le.txt" "$rt/db/u16be.dat" "$rt/db/u8bom.txt"
rm -f "$rt/db/pipe"
rtm="$tmp/mut/rt-utf16.sh"; cp "$parity" "$rtm"
if replace_in "$rtm" 'utf16 = data[:2] in (b"\xff\xfe", b"\xfe\xff")' 'utf16 = False'; then
  python3 -B -c 'import sys; open(sys.argv[1] + "/u16le.txt", "wb").write(b"\xff\xfe" + sys.argv[2].encode("utf-16-le"))' "$rt/db" "$EXF"
  rtp "$parity"; rcc=$rc; outc="$out"; rtp "$rtm"
  if [[ $rcc == 1 && $outc == *'BASE-EXPORTER: u16le.txt'* && ($rc == 0 || $out != *'BASE-EXPORTER: u16le.txt'*) ]]; then echo "RED  mutation parity: UTF-16 detection removed (a UTF-16 compose file is read as binary; control green)"; ok=$((ok + 1)); else flunk "mutation parity: UTF-16 detection removed: GREEN or control not green" "rcc=$rcc rc=$rc"; fi
  rm -f "$rt/db/u16le.txt"
else flunk "mutant parity: UTF-16 detection: anchor not found or no-op"; fi
rtm="$tmp/mut/rt-fifo.sh"; cp "$parity" "$rtm"
if replace_in "$rtm" '        if special_:' '        if False:'; then
  python3 -B -c 'import os, sys; os.mkfifo(sys.argv[1] + "/pipe")' "$rt/db"
  rtp "$parity"; rcc=$rc; outc="$out"; rtp "$rtm" 5
  if [[ $rcc == 1 && $outc == *'`pipe` is not a regular file'* && ($rc == 124 || $rc == 142 || $rc == 143 || $out != *'`pipe` is not a regular file'*) ]]; then echo "RED  mutation parity: the special-file rule removed (the FIFO is opened: the run hangs; control green)"; ok=$((ok + 1)); else flunk "mutation parity: special-file rule removed: GREEN or control not green" "rcc=$rcc rc=$rc"; fi
  rm -f "$rt/db/pipe"
else flunk "mutant parity: special-file rule: anchor not found or no-op"; fi
# the over-64 MiB branch on a real tree. Writing 65 MiB twice costs over 6 s here, so the selftest lowers the bound through
# the script's TEST HOOK (honoured only with PARITY_SELFTEST=1) and writes 2.5 MiB; the real 65 MiB file was measured by hand
hugerun() { PARITY_SELFTEST=1 PARITY_SELFTEST_HUGE_CAP=2097152 rtp "$1" "${2:-60}"; }
head -c 2621440 /dev/zero | tr '\0' ' ' > "$rt/db/huge.txt"
hugerun "$parity"
if [[ $rc == 1 && $out == *'COMPOSE-UNCHECKED-FILE: `huge.txt` is over 2097152 bytes (test hook): it was not read'* && $out != *Traceback* ]]; then pass "real tree: a text file over the bound is COMPOSE-UNCHECKED-FILE, named, with the bound that applied (lowered by the test hook)"; else flunk "real tree: huge text file" "rc=$rc ${out:0:200}"; fi
rtp "$parity"
if [[ $rc == 0 && $out == *"parity-check: OK"* ]]; then pass "real tree: the same 2.5 MiB file without the hook is read as an ordinary large file (green)"; else flunk "real tree: huge.txt without the hook" "rc=$rc ${out:0:200}"; fi
rtm="$tmp/mut/rt-huge.sh"; cp "$parity" "$rtm"
if replace_in "$rtm" '    if len(data) > HUGE_CAP:' '    if False:'; then
  hugerun "$parity"; rcc=$rc; outc="$out"; hugerun "$rtm" 20
  if [[ $rcc == 1 && $outc == *'COMPOSE-UNCHECKED-FILE: `huge.txt`'* && ($rc == 0 || $out != *'COMPOSE-UNCHECKED-FILE: `huge.txt`'*) ]]; then echo "RED  mutation parity: the over-64 MiB branch removed (the huge file is read; control green)"; ok=$((ok + 1)); else flunk "mutation parity: over-64 MiB branch removed: GREEN or control not green" "rcc=$rcc rc=$rc"; fi
else flunk "mutant parity: over-64 MiB branch: anchor not found or no-op"; fi
rm -f "$rt/db/huge.txt"
head -c 2621440 /dev/zero > "$rt/db/huge.bin"
hugerun "$parity"
if [[ $rc == 0 && $out == *"parity-check: OK"* ]]; then pass "real tree: a binary file over the bound is skipped (the NUL check runs first)"; else flunk "real tree: huge binary file" "rc=$rc ${out:0:200}"; fi
rm -f "$rt/db/huge.bin"
# the cap variable alone does nothing: the hook needs PARITY_SELFTEST=1 too (a stray variable must not make the real check skip or refuse)
printf 'services: {other: {image: x}}\n' > "$rt/db/capflag.txt"
capalone() { PARITY_SELFTEST_HUGE_CAP=10 rtp "$1" "${2:-60}"; }
capalone "$parity"
if [[ $rc == 1 && $out == *'COMPOSE-UNKNOWN-FILE: `capflag.txt`'* && $out != *COMPOSE-UNCHECKED-FILE* ]]; then pass "real tree: PARITY_SELFTEST_HUGE_CAP without PARITY_SELFTEST=1 is ignored (COMPOSE-UNKNOWN-FILE, not UNCHECKED)"; else flunk "real tree: cap variable without the flag" "rc=$rc ${out:0:200}"; fi
rtm="$tmp/mut/rt-flag.sh"; cp "$parity" "$rtm"
if replace_in "$rtm" 'os.environ.get("PARITY_SELFTEST") == "1" and ' ''; then
  capalone "$parity"; rcc=$rc; outc="$out"; capalone "$rtm" 20
  if [[ $rcc == 1 && $outc == *'COMPOSE-UNKNOWN-FILE: `capflag.txt`'* && $out == *'COMPOSE-UNCHECKED-FILE: `capflag.txt`'* ]]; then echo "RED  mutation parity: the PARITY_SELFTEST=1 requirement removed (the stray cap bites; control green)"; ok=$((ok + 1)); else flunk "mutation parity: flag requirement removed: GREEN or control not green" "rcc=$rcc rc=$rc"; fi
else flunk "mutant parity: flag requirement: anchor not found or no-op"; fi
rm -f "$rt/db/capflag.txt"
}
DEFER_SLOW=1; defer parity_wrapper_runs; DEFER_SLOW=0

sect "promtool"
# ---- 3. promtool ----------------------------------------------------------------------------------
# red_pair NAME FN CTL MUT: FN must pass on CTL (the unmutated copy) and fail on MUT
red_pair() {
  if ! "$2" "$3" >/dev/null 2>&1; then flunk "mutant $1: its control is not green"
  elif "$2" "$4" >/dev/null 2>&1; then flunk "mutation $1: GREEN (the cases did not notice)"
  else echo "RED  mutation $1"; ok=$((ok + 1)); fi
}
if ((HAVE_PT)); then
  pt() { (cd "$1" && promtool test rules postgres.rules.test.yml >"$tmp/pt.out" 2>&1); }
  expect_ok "promtool test rules passes on the alert tests" pt "$obs/alerts"
  # the tests must be able to go red: raise one threshold on a scratch copy (paired with an untouched copy)
  mkdir -p "$tmp/pt" "$tmp/ptc"; cp "$obs/alerts/"*.yml "$tmp/pt/"; cp "$obs/alerts/"*.yml "$tmp/ptc/"
  replace_in "$tmp/pt/postgres.rules.yml" "pg_wal_size_bytes > 4e9" "pg_wal_size_bytes > 4e19" && red_pair "alert threshold changed: promtool test goes red" pt "$tmp/ptc" "$tmp/pt"
  # the real promtool agrees that the expressions the parity cases call valid ARE valid PromQL
  # (including the ones with a series named like a keyword, which parity must refuse anyway)
  pq="$tmp/valid.rules.yml"; printf 'groups:\n  - name: g\n    rules:\n' > "$pq"; qn=0
  for e in ${PQV[@]+"${PQV[@]}"} "$ex_unknown"; do qn=$((qn + 1)); printf "      - alert: A%s\n        expr: '%s'\n" "$qn" "$e" >> "$pq"; done
  pqt() { promtool check rules "$1" >"$tmp/pq.out" 2>&1; }
  expect_ok "promtool accepts all ${#PQV[@]} expressions the parity cases call valid" pqt "$pq"
else
  echo "SKIP promtool test rules: no promtool on PATH (the parity check still proves every alert has a firing and a non-firing case by reading the test file; db-scrape-test.sh --promtool runs it in the pinned Prometheus image)"
  skipped=$((skipped + 1))
fi

sect "scrape test (fake docker)"
# ---- 4. db-scrape-test.sh against a fake docker --------------------------------------------------------
# The fake answers from prepared files (no helper process per call): FAKE_METRICS for the scrape,
# FAKE_INSPECT for `docker inspect`.
cat > "$tmp/bin/docker" <<'FAKE'
#!/bin/sh
# POSIX sh on purpose: one exec per call, no `env`, no bash start-up (this is called ~15 times per run)
printf '%s\n' "$*" >> "$FAKE_LOG"
[ "${FAKE_HANG:-0}" = 1 ] && exec sleep "${FAKE_HANG_S:-60}"
args="$*"; for lastarg; do :; done
show() { while IFS= read -r l; do printf '%s\n' "$l"; done < "$1"; }
case "$1" in
  compose)
    case "$args" in
      *" down -v "*) exit 0 ;;
      *" up -d --wait"*) exit "${FAKE_UP_RC:-0}" ;;
      *" ps -q exporter"*) echo "fakeexporter0001"; exit 0 ;;
      *" port exporter 9187"*)
        if [ -n "${FAKE_PORT_OUT+x}" ]; then [ -n "$FAKE_PORT_OUT" ] && printf '%s\n' "$FAKE_PORT_OUT"; exit "${FAKE_PORT_RC:-0}"; fi
        if [ "${FAKE_PUBLISHED:-0}" = 1 ]; then echo "0.0.0.0:9187"; exit 0; fi
        echo "no port 9187/tcp for container" >&2; exit 1 ;;
      *" exec -T db wget "*)
        if [ "${FAKE_WGET_FAIL:-0}" = 1 ]; then echo "wget: error" >&2; exit 1; fi
        if [ -e "$FAKE_LOG.revoked" ] && [ "${FAKE_REVOKE_NOOP:-0}" != 1 ]; then show "$FAKE_METRICS_REVOKED"; else show "$FAKE_METRICS"; fi
        exit 0 ;;
      *" exec -T db sh -c "*)
        case "$lastarg" in
          *"REVOKE pg_monitor"*) : > "$FAKE_LOG.revoked"; exit 0 ;;
          *pg_stat_ssl*) echo "${FAKE_SSL:-1/1}"; exit 0 ;;
          *rolsuper*) echo "${FAKE_ROLSUPER:-f}"; exit 0 ;;
          "CREATE TABLE public.monitor_write_probe"* | "INSERT INTO"*)
            [ "${FAKE_WRITE_OK:-0}" = 1 ] && exit 0
            echo "ERROR:  permission denied for schema public" >&2; exit 1 ;;
        esac ;;
    esac
    exit 0 ;;
  inspect)
    # the exporter's configuration in the format the scrape test asks for (cmd/entrypoint/env/mount
    # lines); the canary stands for a secret that must never be printed
    [ "${FAKE_INSPECT_RC:-0}" = 0 ] && show "$FAKE_INSPECT"
    exit "${FAKE_INSPECT_RC:-0}" ;;
  run) exit "${FAKE_RUN_RC:-0}" ;;
esac
exit 0
FAKE
chmod +x "$tmp/bin/docker"

# canned scrapes from the REAL contract: every required name once, so a rename in
# required-metrics.txt keeps this selftest consistent
names=()
while IFS= read -r l; do
  l="${l%%#*}"; l="${l//[[:space:]]/}"; [[ -n $l ]] && names+=("$l")
done < "$obs/required-metrics.txt"
nreq=${#names[@]}
mk_scrape() { # FILE PG_UP WAL_METRICS(1|0) WAL_COLLECTOR(1|0) [EXTRA_LINE]
  local n
  { echo "# canned scrape"; echo "pg_up $2"
    for n in ${names[@]+"${names[@]}"}; do
      [[ $n == pg_up ]] && continue
      [[ $3 == 0 && $n == pg_wal_size_bytes ]] && continue
      [[ $3 == 0 && $n == pg_wal_segments ]] && continue
      echo "$n{datname=\"app\"} 1"
    done
    echo "pg_scrape_collector_success{collector=\"wal\"} $4"
    [[ -z ${5:-} ]] || echo "$5"; } > "$1"
}
mk_scrape "$tmp/m.ok" 1 1 1
mk_scrape "$tmp/m.revoked" 1 0 0                                                       # what the revoke does on the pinned images
mk_scrape "$tmp/m.revoked.pgup0" 0 0 0
mk_scrape "$tmp/m.revoked.walstat" 1 0 0 'pg_scrape_collector_success{collector="stat_statements"} 0'
# ONE scrape that is bad in every way a scenario below looks for: the cases share this run
mk_scrape "$tmp/m.allbad" 0 0 1 'pg_scrape_collector_success{collector="stat_statements"} 0'
BAD_ENV=(FAKE_METRICS="$tmp/m.allbad" FAKE_PUBLISHED=1 FAKE_ROLSUPER=t FAKE_WRITE_OK=1 FAKE_SSL=0/1)

# the canned `docker inspect`, built from the REAL allowlist so the two cannot drift apart
al_arg=(); al_ep=(); al_mount=(); al_env=()
while IFS= read -r l; do
  l="${l%%#*}"; [[ -n ${l//[[:space:]]/} ]] || continue
  read -r k v w <<<"$l"
  case "$k" in arg) al_arg+=("$v") ;; entrypoint) al_ep+=("$v") ;; env) al_env+=("$v") ;; mount) al_mount+=("$w") ;; esac
done < "$obs/exporter-allowlist.txt"
GOOD_URI='db:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt'
mk_insp() { # FILE [URI [ENTRYPOINT [OMITTED-MOUNT [EXTRA-LINES [ENV-OVERRIDE]]]]]; ENV-OVERRIDE is NAME=VALUE (replace) or -NAME (drop)
  local f="$1" uri="${2:-$GOOD_URI}" ep="${3:-${al_ep[0]}}" omit="${4:-}" extra="${5:-}" ovr="${6:-}" a m e n
  {
    for a in ${al_arg[@]+"${al_arg[@]}"}; do printf 'cmd "%s"\n' "$a"; done
    printf 'entrypoint "%s"\n' "$ep"
    printf 'env "PATH=/usr/bin"\n'
    for e in ${al_env[@]+"${al_env[@]}"}; do   # the running environment is the allow-listed pairs, so the two cannot drift
      n="${e%%=*}"
      [[ $n == DATA_SOURCE_URI ]] && e="$n=$uri"
      [[ $ovr == "-$n" ]] && continue
      [[ -n $ovr && $ovr == "$n="* ]] && e="$ovr"
      printf 'env "%s"\n' "$e"
    done
    for m in ${al_mount[@]+"${al_mount[@]}"}; do [[ $m == "$omit" ]] || printf 'mount "%s"\n' "$m"; done
    [[ -z $extra ]] || printf '%s\n' "$extra"
  } > "$f"
}
mk_insp "$tmp/i.ok"
insn=0; NK=(); NP=()
# a canned inspect per scenario; the path is returned in $INSP (the same arguments give the same
# file, so the run that uses it is found in the cache)
new_insp() {
  local key="$*" i
  for i in "${!NK[@]}"; do if [[ ${NK[i]} == "$key" ]]; then INSP="${NP[i]}"; return 0; fi; done
  insn=$((insn + 1)); INSP="$tmp/i.${JOBTAG}.$insn"; mk_insp "$INSP" "$@"; NK+=("$key"); NP+=("$INSP")
}

# srun SCRIPT [VAR=val...] [-- args...] -> out, rc, LOGF. A run is CACHED by (script, environment,
# arguments): scenarios that only read different lines of the same run do not pay for it twice.
# The real script runs with its default db dir; every COPY gets --db-dir (it is not next to ../db).
RK=(); RO=(); RR=(); RL=()
srun() {
  local s="$1" envs=() key i n dbarg=(); shift
  while (($#)) && [[ $1 != -- ]]; do envs+=("$1"); shift; done
  (($#)) && shift
  key="$s|${envs[*]-}|$*"
  for i in "${!RK[@]}"; do
    if [[ ${RK[i]} == "$key" ]]; then out="${RO[i]}"; rc="${RR[i]}"; LOGF="${RL[i]}"; return 0; fi
  done
  n=${#RK[@]}; LOGF="$tmp/runs/${JOBTAG}.$n.log"; : > "$LOGF"
  [[ $s == "$scrape" ]] || dbarg=(--db-dir "$dbdir")
  out="$(env PATH="$tmp/bin:$PATH" FAKE_LOG="$LOGF" FAKE_METRICS="$tmp/m.ok" FAKE_METRICS_REVOKED="$tmp/m.revoked" FAKE_INSPECT="$tmp/i.ok" \
    ${envs[@]+"${envs[@]}"} bash "$s" ${dbarg[@]+"${dbarg[@]}"} "$@" 2>&1)"; rc=$?
  RK[n]="$key"; RO[n]="$out"; RR[n]="$rc"; RL[n]="$LOGF"
}
projof() { [[ $out =~ \((dbscrape-[0-9]+) ]] && echo "${BASH_REMATCH[1]}"; }
sdb() { if [[ $1 == "$scrape" ]]; then SDB=(); else SDB=(--db-dir "$dbdir"); fi; }   # the db dir argument a direct run needs

# The plain cases below run on PLAIN, a VERBATIM copy of the script (placed where every mutant is
# placed, with --db-dir), so a mutant's control IS the plain run, not a second one. Only the
# default-db-dir run (sc_clean), usage, and the no-docker cases use the script itself.
PLAIN="$tmp/mut/ctl-db-scrape-test.sh"; cp "$scrape" "$PLAIN"
NASSERT=$((nreq + 12))
sc_clean() {
  srun "$1"
  [[ $rc == 0 && $out == *"db-scrape-test: $NASSERT assertions, $NASSERT ok, 0 failed"* && $out == *"PASS exporter-args-allowlisted"* \
    && $out == *"PASS exporter-env-allowlisted"* && $out == *"PASS exporter-mounts-expected"* ]]
}
# the scenarios that read the shared, bad-in-every-way run
sc_pgup() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL pg-up: pg_up is '0'"* ]]; }
sc_missing() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL required-metric pg_wal_size_bytes"* ]]; }
sc_collector() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL collectors-succeed: failing: collector=\"stat_statements\""* ]]; }
sc_published() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL exporter-not-published"* ]]; }
sc_super() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL monitor-not-superuser"* ]]; }
sc_write() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL monitor-cannot-create"* && $out == *"FAIL monitor-cannot-write"* ]]; }
sc_ssl_bad() { srun "$1" "${BAD_ENV[@]}"; [[ $rc == 1 && $out == *"FAIL exporter-session-encrypted"* ]]; }
sc_nodocker() { sdb "$1"; out="$(env PATH="$tmp/empty" "$BASH" "$1" ${SDB[@]+"${SDB[@]}"} 2>&1)"; rc=$?; [[ $rc == 2 && $out == *"docker not found"* ]]; }
sc_usage() { out="$(bash "$1" --bogus 2>&1)"; rc=$?; [[ $rc == 2 && $out == *usage* ]]; }
# teardown: exactly one `down -v`, of the project the run printed, and no docker call at
# all outside that project; two runs never share a project name
sc_teardown() {
  local p1 p2 line downs=0 foreign=0
  srun "$1"; p1="$(projof)"; [[ $p1 =~ ^dbscrape-[0-9]+$ ]] || return 1
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    case "$line" in
      "compose -p $p1 "*) [[ $line == *" down -v "* ]] && downs=$((downs + 1)) ;;
      "inspect -f "*" fakeexporter0001") ;;  # its own exporter container
      *) foreign=$((foreign + 1)) ;;
    esac
  done < "$LOGF"
  ((downs == 1 && foreign == 0)) || return 1
  [[ $(tail -n 1 "$LOGF") == "compose -p $p1 "*" down -v --remove-orphans" ]] || return 1  # last call of all
  srun "$1" FAKE_RUN_ID=second; p2="$(projof)"; [[ -n $p2 && $p2 != "$p1" ]]
}
sc_teardown_on_failed_start() {
  srun "$1" FAKE_UP_RC=1
  [[ $rc == 2 && $out == *"FAIL START"* ]] || return 1
  grep -q -E '^compose -p dbscrape-[0-9]+ .* down -v --remove-orphans$' "$LOGF"
}
sc_teardown_on_failed_assertion() { srun "$1" "${BAD_ENV[@]}"; grep -q -E '^compose -p dbscrape-[0-9]+ .* down -v --remove-orphans$' "$LOGF"; }
sc_mutate() {
  srun "$1" -- --mutate revoke-monitor
  [[ $rc == 1 && $out == *"RED as intended"* ]] && grep -q 'REVOKE pg_monitor FROM app_monitor' "$LOGF" && grep -q -E ' down -v ' "$LOGF"
}
# the revoke is judged by its SPECIFIC effect: exit 1 only for the failures it explains
sc_mutate_broken_scrape() { srun "$1" FAKE_WGET_FAIL=1 -- --mutate revoke-monitor; [[ $rc == 3 && $out == *"broke for another reason"* && $out == *"FAIL scrape-fetched"* ]]; }
sc_mutate_pgup0() { srun "$1" FAKE_METRICS_REVOKED="$tmp/m.revoked.pgup0" -- --mutate revoke-monitor; [[ $rc == 3 && $out == *"broke for another reason"* ]]; }
sc_mutate_unrelated() { srun "$1" FAKE_ROLSUPER=t -- --mutate revoke-monitor; [[ $rc == 3 && $out == *"FAIL monitor-not-superuser"* ]]; }
sc_mutate_ssl() { srun "$1" FAKE_SSL=0/1 -- --mutate revoke-monitor; [[ $rc == 3 ]]; }
# wal missing AND a collector that is neither wal nor database fails: not explained by the revoke
sc_mutate_walstat() { srun "$1" FAKE_METRICS_REVOKED="$tmp/m.revoked.walstat" -- --mutate revoke-monitor; [[ $rc == 3 && $out == *"broke for another reason"* ]]; }
sc_mutate_nodocker() { sdb "$1"; out="$(env PATH="$tmp/empty" "$BASH" "$1" ${SDB[@]+"${SDB[@]}"} --mutate revoke-monitor 2>&1)"; rc=$?; [[ $rc == 2 && $out == *"docker not found"* ]]; }
sc_mutate_start_fails() { srun "$1" FAKE_UP_RC=1 -- --mutate revoke-monitor; [[ $rc == 2 && $out == *"FAIL START"* ]]; }
sc_mutate_survivor() { srun "$1" FAKE_REVOKE_NOOP=1 -- --mutate revoke-monitor; [[ $rc == 4 && $out == *"MUTATION SURVIVED"* ]]; }
sc_no_revoke_without_mutate() { srun "$1"; ! grep -q 'REVOKE' "$LOGF"; }
# The property, not a stopwatch: the run gave up THROUGH ITS OWN timeout path (the killed call is
# reported as rc 124 in the FAIL START line, exit 2). Only a generous ceiling (HANG_CEIL, default
# 60 s) bounds the run, so a loaded machine cannot turn this red; without the kill the call just
# finishes by itself, there is no rc 124 and the case is red.
sc_hang() {
  sdb "$1"
  local hl="$tmp/hang.${JOBTAG}.log"; : > "$hl"
  out="$(tmo "${HANG_CEIL:-60}" env PATH="$tmp/bin:$PATH" FAKE_LOG="$hl" FAKE_HANG=1 FAKE_HANG_S="${HANGS:-120}" DB_SCRAPE_BUDGET_S=2 DB_SCRAPE_CLEANUP_S=1 bash "$1" ${SDB[@]+"${SDB[@]}"} 2>&1)"; rc=$?
  [[ $rc == 2 && $out == *"FAIL START"* && $out == *"(rc 124)"* ]]
}
sc_hang_short() { HANGS=3 HANG_CEIL=20 sc_hang "$1"; }
# the exporter's own connection settings, read from its container (never printed whole)
sc_tls() { # SCRIPT URI WANT-substring
  new_insp "$2"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-tls-verify-full"* && $out == *"$3"* && $out != *hunter2zz* && $out != *"DATA_SOURCE_PASS_FILE"* ]]
}
sc_tls_ok() { srun "$1"; [[ $rc == 0 && $out == *"PASS exporter-tls-verify-full: sslmode=verify-full sslrootcert=/tls/server.crt"* && $out != *hunter2zz* ]]; }
sc_ssl() { srun "$1" "FAKE_SSL=$2"; [[ $rc == 1 && $out == *"FAIL exporter-session-encrypted"* ]]; }
sc_inspect_fails() {
  srun "$1" FAKE_INSPECT_RC=1
  [[ $rc == 1 && $out == *"FAIL exporter-tls-verify-full: docker inspect failed"* && $out == *"FAIL exporter-args-allowlisted: docker inspect failed"* \
    && $out == *"FAIL exporter-env-allowlisted: docker inspect failed"* && $out == *"FAIL exporter-mounts-expected: docker inspect failed"* ]]
}
# B1: a downgrade through anything the allowlist does not list is RED where tls-verify-full cannot look
ARGS_BAD=$'cmd "--datasource.uri=db:5432/app?sslmode=require&pw=hunter2zz"\ncmd "--datasource.uri-file=/x"\ncmd "--config.file=/x"\ncmd "--web.config.file=/y"\ncmd "--collector.stat_statements.limit=999"\ncmd "--bogus.flag"'
sc_args_bad() {
  new_insp "" "" "" "$ARGS_BAD"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-args-allowlisted"* && $out == *" --datasource.uri "* && $out == *" --datasource.uri-file "* && $out == *" --config.file "* \
    && $out == *" --web.config.file "* && $out == *" --collector.stat_statements.limit "* && $out == *" --bogus.flag"* \
    && $out == *"PASS exporter-tls-verify-full"* && $out != *"sslmode=require"* && $out != *hunter2zz* ]]
}
sc_args_disable() {
  new_insp "" "" "" 'cmd "--datasource.uri=db:5432/app?sslmode=disable"'; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-args-allowlisted"* && $out == *"PASS exporter-tls-verify-full"* && $out != *"sslmode=disable"* ]]
}
ENV_BAD=$'env "DATA_SOURCE_URI_FILE=/x"\nenv "DATA_SOURCE_NAME=postgresql://u:hunter2zz@db/app?sslmode=disable"\nenv "PGSSLMODE=disable"\nenv "DATA_SOURCE_PASS=hunter2zz"\nenv "PG_EXPORTER_PASSWORD=x"'
sc_env_bad() {
  new_insp "" "" "" "$ENV_BAD"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-env-allowlisted"* && $out == *" DATA_SOURCE_URI_FILE "* && $out == *" DATA_SOURCE_NAME "* && $out == *" PGSSLMODE "* \
    && $out == *" DATA_SOURCE_PASS "* && $out == *" PG_EXPORTER_PASSWORD"* && $out != *hunter2zz* && $out != *"PASS exporter-env-allowlisted"* ]]
}
# the running environment is judged by exact NAME=VALUE; only NAMES are printed
sc_env_value() { # SCRIPT NAME=VALUE (the wrong value) NAME
  new_insp "" "" "" "" "$2"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-env-allowlisted: "*"value differs from the allowlist (values hidden): $3"* && $out != *"PASS exporter-env-allowlisted"* \
    && $out != *hunter2zz* && $out != *evil* && $out != *db_superuser_password* ]]
}
sc_env_host() { # the URI points at another host: the TLS assertion still passes, the exact value does not
  new_insp "evil:5432/app?sslmode=verify-full&sslrootcert=/tls/server.crt"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"PASS exporter-tls-verify-full"* && $out == *"value differs from the allowlist (values hidden): DATA_SOURCE_URI"* && $out != *evil* ]]
}
sc_env_missing() { new_insp "" "" "" "" "-DATA_SOURCE_USER"; srun "$1" "FAKE_INSPECT=$INSP"; [[ $rc == 1 && $out == *"FAIL exporter-env-allowlisted: variables missing: DATA_SOURCE_USER"* ]]; }
sc_mounts_bad() {
  new_insp "" "" "/tls" 'mount "/etc/exporter.yml"'; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-mounts-expected: mounts: unexpected [/etc/exporter.yml] missing [/tls]"* ]]
}
sc_entrypoint_bad() {
  new_insp "" "/bin/sh"; srun "$1" "FAKE_INSPECT=$INSP"
  [[ $rc == 1 && $out == *"FAIL exporter-args-allowlisted: entrypoint is '/bin/sh'"* ]]
}
# `docker compose port` of an unpublished port prints nothing, `:0` or `invalid IP:0`
sc_port_ok() { srun "$1" "FAKE_PORT_OUT=$2"; [[ $rc == 0 && $out == *"PASS exporter-not-published"* ]]; }
sc_port_red() { srun "$1" "FAKE_PORT_OUT=$2"; [[ $rc == 1 && $out == *"FAIL exporter-not-published"* ]]; }
sc_promtool() {
  srun "$1" -- --promtool
  local runl; runl="$(grep '^run ' "$LOGF" | head -n 1)"; local p; p="$(projof)"
  [[ $rc == 0 && $runl == *"--name $p-promtool"* && $runl == *"--network none"* && $runl == *"--cpus 1"* && $runl == *"--memory 1g"* && $runl == *"--tmpfs /tmp"* \
    && $runl == *"quay.io/prometheus/prometheus:v3.16.0@sha256:"* ]] && grep -q "^rm -f $p-promtool\$" "$LOGF"
}
sc_promtool_off() { srun "$1"; ! grep -q '^run ' "$LOGF"; }
# a scenario that is vacuous BY CONSTRUCTION: it runs the script where its db dir does not exist
# (the defect the first version of this file shipped with); only the pairing can notice
sc_misplaced() { out="$(env PATH="$tmp/bin:$PATH" bash "$1" 2>&1)"; rc=$?; [[ $rc == 0 ]]; }

expect_ok "the plain-case copy of the script is verbatim" test "$(<"$PLAIN")" == "$(<"$scrape")"
expect_ok "scrape test: clean scrape -> exit 0, every assertion passed (default db dir)" sc_clean "$scrape"
expect_ok "scrape test: pg_up 0 -> RED" sc_pgup "$PLAIN"
expect_ok "scrape test: a required metric missing -> RED naming it" sc_missing "$PLAIN"
expect_ok "scrape test: a failing collector -> RED" sc_collector "$PLAIN"
expect_ok "scrape test: exporter port published on the host -> RED" sc_published "$PLAIN"
expect_ok "scrape test: monitor role elevated -> RED" sc_super "$PLAIN"
expect_ok "scrape test: monitor role can write -> RED" sc_write "$PLAIN"
expect_ok "scrape test: docker missing -> exit 2" sc_nodocker "$scrape"
expect_ok "scrape test: unknown option -> exit 2" sc_usage "$scrape"
expect_ok "scrape test: teardown is down -v of its own unique project, last, nothing foreign" sc_teardown "$PLAIN"
expect_ok "scrape test: teardown also after a failed start" sc_teardown_on_failed_start "$PLAIN"
expect_ok "scrape test: teardown also after a failed assertion" sc_teardown_on_failed_assertion "$PLAIN"
expect_ok "scrape test: no revoke without --mutate" sc_no_revoke_without_mutate "$PLAIN"
expect_ok "scrape test: --mutate revoke-monitor issues the revoke, goes RED, tears down" sc_mutate "$PLAIN"
expect_ok "scrape test: a mutation that stays green -> exit 4" sc_mutate_survivor "$PLAIN"
expect_ok "scrape test: --mutate, scrape not fetched after the revoke -> exit 3, not RED" sc_mutate_broken_scrape "$PLAIN"
expect_ok "scrape test: --mutate, pg_up 0 after the revoke -> exit 3" sc_mutate_pgup0 "$PLAIN"
expect_ok "scrape test: --mutate, an unrelated assertion fails -> exit 3" sc_mutate_unrelated "$PLAIN"
expect_ok "scrape test: --mutate, the encryption assertion fails -> exit 3" sc_mutate_ssl "$PLAIN"
expect_ok "scrape test: --mutate, wal missing and another collector failing -> exit 3, not RED" sc_mutate_walstat "$PLAIN"
expect_ok "scrape test: --mutate without docker -> exit 2" sc_mutate_nodocker "$scrape"
expect_ok "scrape test: --mutate, the stack does not start -> exit 2" sc_mutate_start_fails "$PLAIN"
expect_ok "scrape test: exporter sslmode=verify-full read from its container" sc_tls_ok "$PLAIN"
expect_ok "scrape test: exporter sslmode=require -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=require&sslrootcert=/tls/server.crt" "sslmode parameters: =require"
expect_ok "scrape test: exporter sslmode=disable -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=disable&sslrootcert=/tls/server.crt" "=disable"
expect_ok "scrape test: exporter sslmode twice -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=verify-full&sslmode=require&sslrootcert=/tls/server.crt" "=verify-full =require"
expect_ok "scrape test: exporter sslmode=verify-fullx -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=verify-fullx&sslrootcert=/tls/server.crt" "=verify-fullx"
expect_ok "scrape test: exporter without sslmode -> RED" sc_tls "$PLAIN" "db:5432/app?sslrootcert=/tls/server.crt" "none"
expect_ok "scrape test: exporter without sslrootcert -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=verify-full" "sslrootcert count 0"
expect_ok "scrape test: exporter with an empty sslrootcert -> RED" sc_tls "$PLAIN" "db:5432/app?sslmode=verify-full&sslrootcert=" "value 'empty'"
expect_ok "scrape test: docker inspect fails -> RED on all four exporter assertions" sc_inspect_fails "$PLAIN"
expect_ok "scrape test: flags --datasource.uri (require), --datasource.uri-file, --config.file, --web.config.file, a changed value, an unknown flag -> RED, values hidden" sc_args_bad "$PLAIN"
expect_ok "scrape test: flag --datasource.uri with sslmode=disable -> RED while tls-verify-full stays green" sc_args_disable "$PLAIN"
expect_ok "scrape test: DATA_SOURCE_URI_FILE, DATA_SOURCE_NAME, PGSSLMODE, DATA_SOURCE_PASS, PG_EXPORTER_PASSWORD -> RED by name, values hidden" sc_env_bad "$PLAIN"
expect_ok "scrape test: a running DATA_SOURCE_USER with another value -> RED by name, value hidden" sc_env_value "$PLAIN" "DATA_SOURCE_USER=hunter2zz" DATA_SOURCE_USER
expect_ok "scrape test: a running DATA_SOURCE_PASS_FILE pointing at the superuser's file -> RED by name, value hidden" sc_env_value "$PLAIN" "DATA_SOURCE_PASS_FILE=/run/secrets/db_superuser_password" DATA_SOURCE_PASS_FILE
expect_ok "scrape test: a running URI with another host -> env RED, tls assertion still green, host hidden" sc_env_host "$PLAIN"
expect_ok "scrape test: a pinned variable missing from the running container -> RED" sc_env_missing "$PLAIN"
expect_ok "scrape test: an extra mount and a missing one -> RED" sc_mounts_bad "$PLAIN"
expect_ok "scrape test: an overridden entrypoint -> RED" sc_entrypoint_bad "$PLAIN"
expect_ok "scrape test: monitor session not encrypted (ssl = f) -> RED" sc_ssl_bad "$PLAIN"
expect_ok "scrape test: one of two monitor sessions not encrypted -> RED" sc_ssl "$PLAIN" 1/2
expect_ok "scrape test: no monitor session visible -> RED" sc_ssl "$PLAIN" 0/0
expect_ok "scrape test: port output empty -> not published" sc_port_ok "$PLAIN" ""
expect_ok "scrape test: port output ':0' and 'invalid IP:0' -> not published" sc_port_ok "$PLAIN" $'invalid IP:0\n:0'
expect_ok "scrape test: port output 0.0.0.0:9187 -> published, RED" sc_port_red "$PLAIN" "0.0.0.0:9187"
expect_ok "scrape test: port output [::]:49153 -> published, RED" sc_port_red "$PLAIN" "[::]:49153"
DEFER_SLOW=1; defer expect_ok "scrape test: a hung docker -> gives up within the budget (exit 2)" sc_hang "$PLAIN"; DEFER_SLOW=0
expect_ok "scrape test: --promtool runs the pinned image, own name, no network, removed" sc_promtool "$PLAIN"
expect_ok "scrape test: no promtool container without --promtool" sc_promtool_off "$PLAIN"
# the call shapes the real docker needs (a fake cannot prove the real flags; these pin them)
srun "$scrape"
if grep -q -E '^compose -p dbscrape-[0-9]+ --env-file [^ ]+ -f [^ ]+/compose.yml -f [^ ]+/compose.observability.yml up -d --wait --wait-timeout [0-9]+$' "$LOGF"; then pass "up uses both compose files and a bounded --wait"; else flunk "up call shape: $(grep ' up ' "$LOGF")"; fi
if grep -q ' exec -T db wget -q -O - http://exporter:9187/metrics$' "$LOGF"; then pass "the scrape goes from the db container to the exporter by service name"; else flunk "scrape call shape"; fi
if grep -q -E '^inspect -f .*\.Config\.Cmd.*\.Config\.Entrypoint.*\.Config\.Env.*\.Mounts.* fakeexporter0001$' "$LOGF"; then pass "ONE docker inspect reads command, entrypoint, environment and mounts"; else flunk "inspect call shape"; fi

sect "db-test recipe + scrape mutants (Makefile pin)"
# ---- 5. the db-test recipe runs the checks in the pinned order -------------------------------------
# mk_pin MAKEFILE: in the `db-test` recipe, in this order: the parity check, the bootstrap test(s),
# the scrape test, then the --mutate line with its exit-1 requirement. A text pin of ONE recipe.
mk_pin() {
  local in=0 found=0 n=0 l ip=0 ib1=0 ib2=0 isc=0 im=0 sel=1
  # SELECTORS (DB_VARIANT): CI runs one leg per variant, so each check must be reachable from `all` AND
  # from exactly its own leg: parity on every leg (no case wrapper), bootstrap plain / promtool on `plain`,
  # bootstrap timescale / revoke-monitor on `timescale`.
  while IFS= read -r l; do
    if ((in)); then
      [[ $l == $'\t'* || -z $l ]] || break
      [[ -z $l ]] && continue
      n=$((n + 1))
      case "$l" in
        *db/observability/parity-check.sh*) ((ip)) || ip=$n; [[ $l == *case* ]] && sel=0 ;;
        *"db-bootstrap-test.sh --variant plain"*) ((ib1)) || ib1=$n; ib2=$n; [[ $l == *'in all|plain) bash '* ]] || sel=0 ;;
        *"db-bootstrap-test.sh --variant timescale"*) ((ib1)) || ib1=$n; ib2=$n; [[ $l == *'in all|timescale) bash '* ]] || sel=0 ;;
        *db-bootstrap-test.sh*) ((ib1)) || ib1=$n; ib2=$n; sel=0 ;;
        *"db-scrape-test.sh --promtool"*) isc=$n; [[ $l == *'in all|plain) bash '* ]] || sel=0 ;;
        *"db-scrape-test.sh --mutate revoke-monitor"*"-eq 1"*) im=$n; [[ $l == *'in all|timescale) bash '* ]] || sel=0 ;;
      esac
    elif [[ $l == "db-test:"* ]]; then in=1; found=1; fi
  done < "$1"
  ((found)) || { echo "selftest: no db-test recipe in $1" >&2; return 1; }
  ((sel)) && ((ip > 0 && ib1 > ip && ib2 >= ib1 && isc > ib2 && im > isc))
}
if [[ -r $makefile ]]; then expect_ok "Makefile db-test: parity, bootstrap, scrape, then --mutate with its exit-1 requirement, in that order" mk_pin "$makefile"
else flunk "Makefile db-test pin" "cannot read $makefile"; fi

sect "scrape-test mutants"
# ---- 6. mutations of the scrape test and the Makefile: PAIRED --------------------------------------
# vverdict NAME SRC ANCHOR REPL FN ARGS...: sets VV to
#   NOANCHOR   the patch did not apply or changed nothing
#   NOCONTROL  FN is not green on an UNMUTATED copy placed the same way (the scenario is vacuous)
#   GREEN      FN stayed green on the mutated copy (the cases did not notice)
#   RED        FN went red on the mutated copy while green on its control
CK=(); CR=(); vn=0
vverdict() {
  local src="$2" anchor="$3" repl="$4" fn="$5" base copy ctl key i res=-1; shift 5
  base="${src##*/}"; vn=$((vn + 1)); copy="$tmp/mut/m$vn-$base"; ctl="$tmp/mut/ctl-$base"
  [[ -e $ctl ]] || cp "$src" "$ctl"
  cp "$src" "$copy"
  replace_in "$copy" "$anchor" "$repl" 2>/dev/null || { VV=NOANCHOR; return 0; }
  key="$fn|$*"
  for i in "${!CK[@]}"; do [[ ${CK[i]} == "$key" ]] && res="${CR[i]}"; done
  if ((res < 0)); then
    if "$fn" "$ctl" "$@" >/dev/null 2>&1; then res=0; else res=1; sdebug "control of $fn"; fi
    CK+=("$key"); CR+=("$res")
  fi
  ((res == 0)) || { VV=NOCONTROL; return 0; }
  out=""; rc=0   # what the scenario leaves behind is the MUTANT's run (scenarios that run no script leave these empty)
  if "$fn" "$copy" "$@" >/dev/null 2>&1; then VV=GREEN
  elif crashed "$rc" "$out"; then VV=CRASH; sdebug "crashed mutant of $fn"
  else VV=RED; fi
}
# crashed RC OUTPUT: the mutant died of a shell error rather than failing the guarded assertion.
# A RED caused by `unbound variable` or a typo proves nothing about the check the mutant targets.
CRASH_RE='unbound variable|command not found|syntax error|bash: [^ ]*: No such file or directory'
crashed() { [[ $1 == 126 || $1 == 127 || ($1 -ge 129 && $1 -le 159) || $2 =~ $CRASH_RE ]]; }
# the meta-cases: a vacuous setup is REPORTED, and a patch that changes nothing too
vverdict "meta" "$scrape" 'proj="dbscrape-$$"' 'proj="dbscrape-fixed"' sc_misplaced
if [[ $VV == NOCONTROL ]]; then pass "meta: a scenario that fails on the unmutated copy is reported as: control is not green"; else flunk "meta: vacuous setup was judged $VV, not NOCONTROL"; fi
vverdict "meta" "$scrape" 'proj="dbscrape-$$"' 'proj="dbscrape-$$"' sc_clean
if [[ $VV == NOANCHOR ]]; then pass "meta: a patch that changes nothing is a failure, not a pass"; else flunk "meta: a no-op patch was judged $VV"; fi
# the crash class: a mutant that dies of `unbound variable` is CRASH, never RED (the shape of the old
# `if true; then` mutant of the TLS assertion, which left MSG unset)
vverdict "meta" "$scrape" 'if exporter_tls; then' 'if true; then' sc_tls "db:5432/app?sslmode=require&sslrootcert=/tls/server.crt" "sslmode"
if [[ $VV == CRASH ]]; then pass "meta: a mutant that dies of an unbound variable is reported as crashed, not RED"; else flunk "meta: a crashing mutant was judged $VV, not CRASH"; fi
vverdict "meta" "$scrape" 'THIS ANCHOR DOES NOT EXIST' 'x' sc_clean
if [[ $VV == NOANCHOR ]]; then pass "meta: an anchor that is not found is a failure"; else flunk "meta: a missing anchor was judged $VV"; fi

PORT_RE=':[1-9][0-9]*[[:space:]]*$'   # the scrape test's published-port regex, literally
vmut "scrape test: required-metric check removed" "$scrape" 'if [[ $l == "PASS "* ]]; then emit PASS "required-metric ${l#PASS }"; else emit FAIL "required-metric ${l#FAIL }" "absent from the scrape"; fi' 'emit PASS "required-metric ${l#* }"' sc_missing
vmut "scrape test: pg_up check removed" "$scrape" 'if [[ $up == 1 ]]; then' 'if true; then' sc_pgup
# the watchdog is killed with KILL: a TERM right after its fork runs the parent's traps in it (cleanup deletes the scratch dir)
# The race (a TERM before the forked watchdog resets the parent's traps) was NOT reproducible on 300 immediate
# commands here, so the check stays textual but is anchored: a non-comment line of bounded()'s own body that IS the
# command `kill -KILL "$wd"` (a comment or a string that mentions it does not count).
sc_wd_kill() { local n; n="$(sed -n '/^bounded() {$/,/^}$/p' "$1" | grep -v '^[[:space:]]*#' | grep -cE '^[[:space:]]*kill -KILL "\$wd"([[:space:]]|;|$)')"; ((n >= 1)); }
expect_ok "scrape test: the watchdog is killed with KILL, never a trap-able signal" sc_wd_kill "$scrape"
vmut "scrape test: watchdog killed with TERM (its fork-time trap race deletes the scratch dir)" "$scrape" 'kill -KILL "$wd"' 'kill "$wd"' sc_wd_kill
vmut "scrape test: watchdog killed with TERM, the KILL command left only in a comment" "$scrape" $'  kill -KILL "$wd" 2>/dev/null; wait "$wd" 2>/dev/null' $'  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null  # was: kill -KILL "$wd" 2>/dev/null' sc_wd_kill
vmut "scrape test: cleanup/project with a fixed name instead of the unique one" "$scrape" 'proj="dbscrape-$$"' 'proj="dbscrape-fixed"' sc_teardown
vmut "scrape test: teardown trap removed" "$scrape" 'trap cleanup EXIT' ':' sc_teardown
vmut "scrape test: published-port check removed" "$scrape" "grep -Eq '$PORT_RE' \"\$last\"; then" 'false; then' sc_published
vmut "scrape test: port regex ':[0-9]+' reads 'invalid IP:0' as published" "$scrape" "grep -Eq '$PORT_RE'" "grep -Eq ':[0-9]+'" sc_port_ok $'invalid IP:0\n:0'
vmut "scrape test: promtool container without a writable /tmp" "$scrape" '--tmpfs /tmp:rw,noexec,nosuid,size=64m ' '' sc_promtool
vmut "scrape test: exporter TLS assertion removed" "$scrape" 'if exporter_tls; then' 'if exporter_tls || true; then' sc_tls "db:5432/app?sslmode=require&sslrootcert=/tls/server.crt" "sslmode"
vmut "scrape test: duplicated sslmode accepted" "$scrape" '((nmodes == 1 && nvf == 1 && nroot == 1))' '((nvf >= 1 && nroot == 1))' sc_tls "db:5432/app?sslmode=verify-full&sslmode=require&sslrootcert=/tls/server.crt" "sslmode"
vmut "scrape test: encryption assertion ignores unencrypted sessions" "$scrape" '[[ ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]]; then' 'true; then' sc_ssl_bad
vmut "scrape test: any failure counts as the revoke being detected" "$scrape" '    if ((broke == 0)); then' '    if true; then' sc_mutate_broken_scrape
vmut "scrape test: --mutate no longer revokes" "$scrape" 'if ! sup_psql '"'"'REVOKE pg_monitor FROM app_monitor'"'"'; then' 'if false; then' sc_mutate
vmut "scrape test: a surviving mutation reported as RED" "$scrape" 'so the test is vacuous"; exit 4' 'so the test is vacuous"; exit 1' sc_mutate_survivor
# the watchdog no longer kills: each hung call runs its full 4 s, three calls exceed the 8 s allowance
DEFER_SLOW=1; vmut "scrape test: watchdog kill removed (hung docker is no longer bounded)" "$scrape" 'kill -KILL "$pid" 2>/dev/null' 'true' sc_hang_short; DEFER_SLOW=0
# B1: the allowlist applied to the RUNNING container
vmut "scrape test: command allowlist check removed (a --datasource.uri flag passes)" "$scrape" 'in_list "$a" ${a_arg[@]+"${a_arg[@]}"} || bad="$bad ${a%%=*}"' 'true' sc_args_bad
vmut "scrape test: command allowlist check removed (sslmode=disable flag passes)" "$scrape" 'in_list "$a" ${a_arg[@]+"${a_arg[@]}"} || bad="$bad ${a%%=*}"' 'true' sc_args_disable
vmut "scrape test: variable allowlist check removed (DATA_SOURCE_URI_FILE passes)" "$scrape" 'if in_list "$n" ${a_envn[@]+"${a_envn[@]}"}; then diff="$diff $n"; else bad="$bad $n"; fi' ':' sc_env_bad
vmut "scrape test: image-baked variables not allowed (PATH reported)" "$scrape" '    if in_list "$n" ${a_ienv[@]+"${a_ienv[@]}"}; then continue; fi' '    :' sc_clean
vmut "scrape test: variable values compared by name only (another user passes)" "$scrape" '    if in_list "$p" ${a_env[@]+"${a_env[@]}"}; then continue; fi' '    if in_list "$n" ${a_envn[@]+"${a_envn[@]}"}; then continue; fi' sc_env_value "DATA_SOURCE_USER=hunter2zz" DATA_SOURCE_USER
vmut "scrape test: variable values compared by name only (another host passes)" "$scrape" '    if in_list "$p" ${a_env[@]+"${a_env[@]}"}; then continue; fi' '    if in_list "$n" ${a_envn[@]+"${a_envn[@]}"}; then continue; fi' sc_env_host
vmut "scrape test: a missing pinned variable not noticed" "$scrape" '  for n in ${a_env[@]+"${a_env[@]}"}; do in_list "$n" ${env_pairs[@]+"${env_pairs[@]}"} || miss="$miss ${n%%=*}"; done' '  :' sc_env_missing
vmut "scrape test: mount check removed (a config file mount passes)" "$scrape" '[[ -z $bad && -z $miss ]] ||' 'true ||' sc_mounts_bad
vmut "scrape test: missing mounts not noticed" "$scrape" 'for m in ${a_mount[@]+"${a_mount[@]}"}; do in_list "$m" ${mounts[@]+"${mounts[@]}"} || miss="$miss $m"; done' ':' sc_mounts_bad
vmut "scrape test: entrypoint comparison removed" "$scrape" '[[ $e == "$w" ]] ||' 'true ||' sc_entrypoint_bad
vmut "scrape test: argument values printed (a value could carry a password)" "$scrape" 'bad="$bad ${a%%=*}"' 'bad="$bad $a"' sc_args_bad
vmut "scrape test: a differing variable printed with its value" "$scrape" 'then diff="$diff $n"; else' 'then diff="$diff $p"; else' sc_env_value "DATA_SOURCE_USER=hunter2zz" DATA_SOURCE_USER
vmut "scrape test: a failing inspect passes the exporter assertions" "$scrape" 'insp_err="docker inspect failed"; : > "$last"; return 1; fi' 'insp_err="docker inspect failed"; : > "$last"; return 0; fi' sc_inspect_fails
vmut "scrape test: a third failing collector explained by the revoke" "$scrape" '[[ -n $bad && -z $rest ]] || broke=1' ':' sc_mutate_walstat
# the Makefile pin
vmut "Makefile: the parity line removed from db-test" "$makefile" $'\t@bash prod-new/modules/db-postgres/db/observability/parity-check.sh\n' '' mk_pin
vmut "Makefile: the scrape test removed from db-test" "$makefile" $'\t@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --promtool ;; esac\n' '' mk_pin
vmut "Makefile: the --mutate exit-1 requirement removed" "$makefile" '[ $$rc -eq 1 ]' 'true' mk_pin
# the DB_VARIANT selectors: each check reachable from `all` and from exactly its own CI leg
vmut "Makefile: revoke-monitor selector all|timescale -> all (the timescale leg never runs it)" "$makefile" 'all|timescale) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --mutate' 'all) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --mutate' mk_pin
vmut "Makefile: timescale bootstrap selector all|timescale -> none (no leg runs it)" "$makefile" 'all|timescale) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh' 'none) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh' mk_pin
vmut "Makefile: promtool selector all|plain -> all (the plain leg never runs it)" "$makefile" 'all|plain) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --promtool' 'all) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --promtool' mk_pin
vmut "Makefile: plain bootstrap selector all|plain -> all (the plain leg never runs it)" "$makefile" 'all|plain) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh' 'all) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh' mk_pin
vmut "Makefile: parity wrapped in a variant selector (one leg skips it)" "$makefile" $'\t@bash prod-new/modules/db-postgres/db/observability/parity-check.sh\n' $'\t@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/db/observability/parity-check.sh ;; esac\n' mk_pin
vmut "Makefile: parity moved after the bootstrap tests" "$makefile" $'\t@bash prod-new/modules/db-postgres/db/observability/parity-check.sh\n\t@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh --variant plain ;; esac\n' $'\t@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh --variant plain ;; esac\n\t@bash prod-new/modules/db-postgres/db/observability/parity-check.sh\n' mk_pin
sect "backup (role, script, compose: text checks + mutants)"
# ---- 5b2. the backup: roles.sql, backup.sh, compose.yml, 10-roles.sh --------------------------------
# Pure text checks (a role name built by string concatenation, e.g. 'app_'||'backup', is invisible to them: the live
# membership and privilege assertions in db-bootstrap-test.sh are the backstop for that), no docker: the LIVE proof (role attributes, a real dump, restore, stamp mode) is
# db-bootstrap-test.sh in CI. Comments are stripped BEFORE matching (shell: `#`, SQL: `--`), shell lines are
# joined over a trailing backslash, and every command check is anchored on a real command position: a line
# STARTING with the command (optionally `if !`, or `VAR="$(`), so a string, a variable or a comment that merely
# contains `pg_dump` or the metric name satisfies nothing. NOT covered: a heredoc (backup.sh may contain none:
# that is itself a check), a command hidden behind `eval`/`sh -c`, and a stamp written by a second script.
bk_code() { # FILE: the comment-stripped logical lines of a shell file, as "N:text" (N = first physical line)
  awk '{ l = $0; sub(/^[[:space:]]*#.*/, "", l); sub(/[[:space:]]#.*$/, "", l)
         if (acc == "") st = NR
         if (l ~ /\\[[:space:]]*$/) { sub(/\\[[:space:]]*$/, "", l); acc = acc l " "; next }
         l = acc l; acc = ""
         if (l !~ /^[[:space:]]*$/) print st ":" l }' "$1"
}
bk_sql() { # FILE: one statement per line, `--` comments stripped; every psql meta-command ends a statement
  sed -e 's/--.*$//' -e 's/^\(\\.*\)$/\1;/' -e 's/\(\\gset\)[[:space:]]*$/\1;/' -e 's/\(\\gexec\)[[:space:]]*$/\1;/' "$1" |
    awk 'BEGIN { RS = ";" } { gsub(/\n/, " "); gsub(/[[:space:]]+/, " "); sub(/^ /, ""); sub(/ $/, ""); if ($0 != "") print }'
}
bk_secrets() { awk '/^    secrets:/ { f = 1; next } f && /^      - / { sub(/^      - /, ""); print; next } f { f = 0 }' | tr '\n' ' '; }
# bkcheck DIR: DIR holds bootstrap/{roles.sql,backup.sh,10-roles.sh} and compose.yml. Prints one `BK-<RULE>: ...`
# line per finding; status 1 when there is any.
bkcheck() {
  local d="$1" bkf=0 code="" sq="" cc="" blk="" dl="" fl="" wl="" cmd="" k="" bk_w="" lmax="" wmin="" lchmod="" lmv="" ldump="" lmvd="" a="" keys="" rx="" bk_g="" bk_s="" bk_t=""
  local f="$d/bootstrap/backup.sh"
  [[ -r $f && -r $d/bootstrap/roles.sql && -r $d/bootstrap/10-roles.sh && -r $d/bootstrap/20-extensions.sql && -r $d/bootstrap/99-final.sql && -r $d/bootstrap/timescale/30-timescaledb.sql && -r $d/compose.yml ]] || { echo "BK-FILES: a file of the backup set is missing"; return 1; }
  code="$(bk_code "$f")"
  cmd='^[0-9]+:[[:space:]]*([A-Za-z_][A-Za-z0-9_]*="\$\()?(if ! |! )?'
  grep -qE '^[0-9]+:[[:space:]]*set -euo pipefail[[:space:]]*$' <<<"$code" || { echo "BK-STRICT: no 'set -euo pipefail' code line"; bkf=1; }
  grep -qE '^[0-9]+:[[:space:]]*umask 077[[:space:]]*$' <<<"$code" || { echo "BK-UMASK: no 'umask 077' (the archive must be private)"; bkf=1; }
  if grep -q '<<' <<<"$code"; then echo "BK-HEREDOC: a heredoc in backup.sh (a decoy could hide in it; the order checks do not read heredocs)"; bkf=1; fi
  # the ONE real dump: a command-position line with both flags
  dl="$(grep -E "${cmd}pg_dump[[:space:]]" <<<"$code" | grep -e '--format=custom' | grep -e '--lock-wait-timeout=60s')"
  if [[ $(grep -c . <<<"$dl") != 1 ]]; then echo "BK-DUMP: want exactly one command-position pg_dump line with --format=custom and --lock-wait-timeout=60s, got $(grep -c . <<<"$dl")"; bkf=1; fi
  ldump="${dl%%:*}"
  [[ $dl == *'--file="$dump_tmp"'* && $dl == *'--no-password'* ]] || { echo "BK-DUMP: the dump must write --file=\"\$dump_tmp\" (a temporary name) and pass --no-password"; bkf=1; }
  # the password never in argv: nothing password-like on any pg_dump / pg_restore command line
  fl="$(grep -E "${cmd}(pg_dump|pg_restore)[[:space:]]" <<<"$code")"
  bk_t="$(sed 's/--no-password//' <<<"$fl")"
  if grep -qiE '://|pass|\$pw|\$\(cat|PGPASSWORD' <<<"$bk_t"; then echo "BK-ARGV: a password-like token on a pg_dump/pg_restore command line"; bkf=1; fi
  grep -qE '^[0-9]+:[[:space:]]*export PGPASSFILE[[:space:]]*$' <<<"$code" || { echo "BK-ENV: the password is not handed over by 'export PGPASSFILE' (a 0600 password file)"; bkf=1; }
  grep -qE '^[0-9]+:[[:space:]]*pgpass_dir="\$\(mktemp -d\)"[[:space:]]*$' <<<"$code" || { echo "BK-ENV: the password file is not in a private directory made by 'mktemp -d'"; bkf=1; }
  grep -qE '^[0-9]+:[[:space:]]*trap .*rm -rf "\$pgpass_dir"' <<<"$code" || { echo "BK-ENV: no exit trap removes the password directory"; bkf=1; }
  if grep -q 'PGPASSWORD' <<<"$code"; then echo "BK-ENV: PGPASSWORD in backup.sh (the password must never be in the environment)"; bkf=1; fi
  # verify before the stamp: non-empty, and pg_restore --list
  grep -qE '^[0-9]+:[[:space:]]*\[ -s "\$dump_tmp" \]' <<<"$code" || { echo "BK-VERIFY: no non-empty check of the archive"; bkf=1; }
  grep -qE "${cmd}pg_restore[[:space:]]+--list[[:space:]]" <<<"$code" || { echo "BK-VERIFY: no command-position 'pg_restore --list'"; bkf=1; }
  lmax="$(cut -d: -f1 <<<"$fl" | sort -n | tail -n 1)"
  # the stamp write: a code line with the metric name AND a redirect to the temporary stamp file
  wl="$(grep -F 'postgres_backup_last_success_timestamp_seconds' <<<"$code" | grep -E '>[[:space:]]*"\$prom_tmp"[[:space:]]*$')"
  if [[ -z $wl ]]; then echo "BK-STAMP: no code line writes postgres_backup_last_success_timestamp_seconds to \"\$prom_tmp\""; bkf=1
  else
    wmin="$(cut -d: -f1 <<<"$wl" | sort -n | head -n 1)"
    if ! [[ $lmax =~ ^[0-9]+$ && $wmin =~ ^[0-9]+$ ]] || ((wmin <= lmax)); then echo "BK-ORDER: the stamp is written at line ${wmin:-?}, not after the last pg_dump/pg_restore (line ${lmax:-?})"; bkf=1; fi
    [[ $wl == *'%s\n'"'"* ]] || { echo "BK-STAMP: the stamp format does not end in a newline (%s\\n)"; bkf=1; }
  fi
  grep -qE '^[0-9]+:[[:space:]]*prom_tmp="\$backup_dir/' <<<"$code" && grep -qE '^[0-9]+:[[:space:]]*prom_final="\$backup_dir/' <<<"$code" || { echo "BK-STAMP: the temporary and the final stamp are not both in \$backup_dir (a rename across directories is not atomic)"; bkf=1; }
  # chmod 0644 then mv, after the write; the only chmod in the script
  k="$(grep -E '^[0-9]+:[[:space:]]*chmod ' <<<"$code")"
  if [[ $(grep -c . <<<"$k") != 1 ]] || ! grep -qE '^[0-9]+:[[:space:]]*chmod 0644 "\$prom_tmp"[[:space:]]*$' <<<"$k"; then echo "BK-CHMOD: want exactly one chmod, 'chmod 0644 \"\$prom_tmp\"'"; bkf=1; fi
  lchmod="${k%%:*}"
  lmv="$(grep -E '^[0-9]+:[[:space:]]*mv "\$prom_tmp" "\$prom_final"[[:space:]]*$' <<<"$code" | cut -d: -f1)"
  lmvd="$(grep -E '^[0-9]+:[[:space:]]*mv "\$dump_tmp" "\$dump_final"[[:space:]]*$' <<<"$code" | cut -d: -f1)"
  [[ $lmv =~ ^[0-9]+$ && $lchmod =~ ^[0-9]+$ && $wmin =~ ^[0-9]+$ ]] && ((lmv > lchmod && lchmod > wmin)) || { echo "BK-MV: want write < chmod 0644 < mv \"\$prom_tmp\" \"\$prom_final\" (line numbers: write ${wmin:-none}, chmod ${lchmod:-none}, mv ${lmv:-none})"; bkf=1; }
  [[ $lmvd =~ ^[0-9]+$ && $ldump =~ ^[0-9]+$ ]] && ((lmvd > lmax && lmvd > ldump)) || { echo "BK-RENAME: the archive is not renamed from its temporary name after the dump and its verification"; bkf=1; }
  # ---- roles.sql: statements, comments stripped ----
  sq="$(bk_sql "$d/bootstrap/roles.sql")"
  a="$(grep -E '^ALTER ROLE app_backup LOGIN ' <<<"$sq")"
  [[ -n $a ]] || { echo "BK-ROLE: no 'ALTER ROLE app_backup LOGIN ...' statement"; bkf=1; }
  for bk_w in NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS 'CONNECTION LIMIT 2'; do
    grep -qF "$bk_w" <<<"$a" || { echo "BK-ROLE: app_backup lacks $bk_w"; bkf=1; }
  done
  rx='(^|[^A-Za-z])(REPLICATION|SUPERUSER|CREATEDB|CREATEROLE|BYPASSRLS)'
  if [[ $a =~ $rx ]]; then echo "BK-ROLE: app_backup carries a positive attribute (REPLICATION, SUPERUSER, CREATEDB, CREATEROLE or BYPASSRLS)"; bkf=1; fi
  for k in 'GRANT USAGE ON SCHEMA app TO [a-z_, ]*app_backup' 'GRANT SELECT ON ALL TABLES IN SCHEMA app TO app_backup' 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup' 'ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app GRANT SELECT ON TABLES TO app_backup' 'ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app GRANT SELECT ON SEQUENCES TO app_backup' 'ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT SELECT ON TABLES TO app_backup' 'ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT SELECT ON SEQUENCES TO app_backup'; do
    grep -qE "^$k\$" <<<"$sq" || { echo "BK-GRANT: missing grant: $k"; bkf=1; }
  done
  grep -qE '^GRANT CONNECT ON DATABASE :"db" TO .*app_backup' <<<"$sq" || { echo "BK-GRANT: app_backup has no CONNECT on the database"; bkf=1; }
  while IFS= read -r k; do
    [[ -z $k ]] && continue
    grep -qE '^GRANT USAGE ON SCHEMA app TO [a-z_, ]*app_backup$|^GRANT SELECT ON ALL (TABLES|SEQUENCES) IN SCHEMA app TO app_backup$|^GRANT CONNECT ON DATABASE :"db" TO [a-z_, ]*app_backup$|^ALTER DEFAULT PRIVILEGES FOR ROLE (app_migrator|app_owner) IN SCHEMA app GRANT SELECT ON (TABLES|SEQUENCES) TO app_backup$' <<<"$k" || { echo "BK-GRANT: app_backup holds more than USAGE/SELECT on schema app (and CONNECT): ${k:0:90}"; bkf=1; }
  done < <(grep -iE 'app_backup' <<<"$sq" | grep -E '^(GRANT|ALTER DEFAULT PRIVILEGES)')
  bk_g="$(grep -iE 'app_backup' <<<"$sq")"
  # every statement that names app_backup is one of the known kinds: ALTER GROUP, DO blocks, CREATE/REVOKE... are not
  while IFS= read -r k; do
    [[ -z $k ]] && continue
    grep -qE '^ALTER ROLE app_backup (LOGIN|SET) |^\\password app_backup$|^SELECT format\(.CREATE ROLE %I., r\) FROM unnest\(|^GRANT |^ALTER DEFAULT PRIVILEGES ' <<<"$k" || { echo "BK-STATEMENT: a statement naming app_backup that is none of the known kinds: ${k:0:90}"; bkf=1; }
  done <<<"$bk_g"
  # a dollar-quoted block hides statements from the splitter above
  if grep -qE '\$[A-Za-z_]*\$' <<<"$sq"; then echo "BK-DOLLAR: a dollar-quoted block in roles.sql (a grant to app_backup could hide in it)"; bkf=1; fi
  # the other bootstrap SQL files: no mention of app_backup, but the Timescale schema grants, line for line
  for k in bootstrap/20-extensions.sql bootstrap/99-final.sql bootstrap/timescale/30-timescaledb.sql; do
    bk_s="$(sed -e 's/--.*$//' -e 's/^[[:space:]]*//' "$d/$k" | grep -i 'app_backup')"
    while IFS= read -r a; do
      [[ -z $a ]] && continue
      case "$k:$a" in
        "bootstrap/timescale/30-timescaledb.sql:EXECUTE format('GRANT USAGE ON SCHEMA %I TO app_backup', s);" | "bootstrap/timescale/30-timescaledb.sql:EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO app_backup', s);" | "bootstrap/timescale/30-timescaledb.sql:EXECUTE format('GRANT SELECT ON ALL SEQUENCES IN SCHEMA %I TO app_backup', s);") ;;
        *) echo "BK-SQLFILES: $k names app_backup outside the allowlist: ${a:0:90}"; bkf=1 ;;
      esac
    done <<<"$bk_s"
  done
  if grep -qE '^GRANT pg_[a-z_]+ TO app_backup|pg_(read|write)_all_data|pg_monitor' <<<"$bk_g"; then echo "BK-PGROLE: app_backup is given a predefined pg_* role"; bkf=1; fi
  for k in statement_timeout lock_timeout idle_in_transaction_session_timeout; do
    grep -qE "^ALTER ROLE app_backup SET $k (=|TO) '?0'?$" <<<"$sq" || { echo "BK-LIMIT: app_backup $k is not set to 0 by an ALTER ROLE statement"; bkf=1; }
  done
  keys="$(grep -E '^ALTER ROLE app_backup SET ' <<<"$sq" | sed -E 's/^ALTER ROLE app_backup SET ([a-z_]+).*/\1/' | sort | tr '\n' ' ')"
  [[ $keys == "idle_in_transaction_session_timeout lock_timeout search_path statement_timeout " ]] || { echo "BK-LIMIT: app_backup settings are '$keys', want exactly the three timeouts and search_path"; bkf=1; }
  if grep -qi 'transaction_timeout' <<<"$sq"; then echo "BK-LIMIT: transaction_timeout appears in roles.sql (it would cap a migration or a dump)"; bkf=1; fi
  for k in app_migrator app_owner; do
    keys="$(grep -E "^ALTER ROLE $k SET " <<<"$sq" | sed -E "s/^ALTER ROLE $k SET ([a-z_]+).*/\1/" | sort | tr '\n' ' ')"
    [[ $keys == "idle_in_transaction_session_timeout lock_timeout search_path statement_timeout " ]] || { echo "BK-LIMIT: $k settings are '$keys': it gained or lost a limit"; bkf=1; }
  done
  keys="$(grep -E '^\\password ' <<<"$sq" | sed 's/^\\password //' | tr '\n' ' ')"
  [[ $keys == "app_migrator app_rw app_ro app_monitor app_backup " ]] || { echo "BK-PASSWORD-ORDER: \\password order is '$keys'"; bkf=1; }
  k="$(sed -e '/^[[:space:]]*#/d' "$d/bootstrap/10-roles.sh" | grep -E '^names=')"
  [[ $k == 'names="db_migrator_password db_app_password db_readonly_password db_monitor_password db_backup_password"' ]] || { echo "BK-PASSWORD-ORDER: 10-roles.sh names= is '$k'"; bkf=1; }
  # ---- compose.yml: the backup service and the secret plumbing ----
  cc="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*$//' "$d/compose.yml")"
  blk="$(awk '/^  backup:/ { f = 1; next } f && /^  [A-Za-z_]+:/ { f = 0 } f && /^[A-Za-z]/ { f = 0 } f' <<<"$cc")"
  [[ -n $blk ]] || { echo "BK-COMPOSE: no backup service"; bkf=1; }
  grep -qE '^    profiles: \["backup"\]$' <<<"$blk" || { echo "BK-COMPOSE: the backup service has no profile (it would start with every up)"; bkf=1; }
  grep -qE '^    user: "70:70"$' <<<"$blk" && grep -qE '^    read_only: true$' <<<"$blk" || { echo "BK-COMPOSE: backup is not read-only uid 70"; bkf=1; }
  grep -qE '^    entrypoint: \["sh", "/bootstrap/backup.sh"\]$' <<<"$blk" && grep -qF './bootstrap/backup.sh:/bootstrap/backup.sh:ro' <<<"$blk" || { echo "BK-COMPOSE: backup does not run the mounted backup.sh"; bkf=1; }
  if grep -qE '^    (ports|environment|env_file):' <<<"$blk"; then echo "BK-COMPOSE: backup publishes a port or sets environment/env_file"; bkf=1; fi
  k="$(bk_secrets <<<"$blk")"
  [[ $k == "db_backup_password " ]] || { echo "BK-SECRETS: the backup service mounts '$k', want exactly db_backup_password"; bkf=1; }
  k="$(awk '/^  db:/ { f = 1; next } f && /^  [A-Za-z_]+:/ { f = 0 } f' <<<"$cc" | bk_secrets)"
  [[ $k == *"db_backup_password "* ]] || { echo "BK-SECRETS: the db service does not mount db_backup_password (roles.sql would read nothing)"; bkf=1; }
  grep -qF 'file: ${DB_SECRETS_DIR:-./secrets}/db_backup_password' <<<"$cc" || { echo "BK-SECRETS: no top-level db_backup_password secret"; bkf=1; }
  return "$bkf"
}
bkroot="$tmp/bk"; bkctl="$bkroot/ctl"; mkdir -p "$bkctl/bootstrap"
mkdir -p "$bkctl/bootstrap/timescale" && cp "$dbdir/bootstrap/timescale/30-timescaledb.sql" "$bkctl/bootstrap/timescale/" && cp "$dbdir/bootstrap/roles.sql" "$dbdir/bootstrap/backup.sh" "$dbdir/bootstrap/10-roles.sh" "$dbdir/bootstrap/20-extensions.sql" "$dbdir/bootstrap/99-final.sql" "$bkctl/bootstrap/" && cp "$dbdir/compose.yml" "$bkctl/"
bk_n=0
bkm_run() { # NAME WANT REL OLD NEW [OLD2 NEW2]: the unmutated copy is green; the patch changes REL; the mutant is RED with a line naming WANT
  local nm="$1" want="$2" rel="$3" md bk_o bk_r
  bk_n=$((bk_n + 1)); md="$bkroot/m$bk_n"; mkdir -p "$md" && cp -R "$bkctl/." "$md/"
  if ((BK_CTL_OK != 1)); then flunk "mutant $nm: its control is not green"; return; fi
  if ! replace_in "$md/$rel" "$4" "$5" 2>/dev/null || { [[ -n ${6:-} ]] && ! replace_in "$md/$rel" "$6" "$7" 2>/dev/null; }; then flunk "mutant $nm: anchor not found or the patch is a no-op, so the mutant did not run"; return; fi
  bk_o="$(bkcheck "$md" 2>&1)"; bk_r=$?
  if ((bk_r != 0)) && [[ $bk_o == *"$want"* ]]; then echo "RED  mutation $nm"; ok=$((ok + 1))
  else flunk "mutation $nm: not RED with '$want' (status $bk_r)" "${bk_o:0:160}"; fi
}
bkg_run() { # NAME REL OLD NEW: a DECOY that must NOT change the verdict (the check still reads the real command)
  local nm="$1" rel="$2" md bk_o bk_r
  bk_n=$((bk_n + 1)); md="$bkroot/m$bk_n"; mkdir -p "$md" && cp -R "$bkctl/." "$md/"
  if ! replace_in "$md/$rel" "$3" "$4" 2>/dev/null; then flunk "decoy $nm: anchor not found or the patch is a no-op"; return; fi
  bk_o="$(bkcheck "$md" 2>&1)"; bk_r=$?
  if ((bk_r == 0)); then pass "decoy stays green: $nm"; else flunk "decoy $nm: turned the check red" "${bk_o:0:160}"; fi
}
BK_CTL_OK=0; if bkcheck "$bkctl" >/dev/null 2>&1; then BK_CTL_OK=1; fi   # the control is the same for every mutant: judged once
bkm() { defer bkm_run "$@"; }
bkg() { defer bkg_run "$@"; }
expect_ok "backup: the text checks are green on the real roles.sql, backup.sh, 10-roles.sh and compose.yml" bkcheck "$bkctl"
BS="bootstrap/backup.sh"; BR="bootstrap/roles.sql"; BY="compose.yml"
TRAP="trap 'rm -f \"\$dump_tmp\" \"\$prom_tmp\"; [ -z \"\$pgpass_dir\" ] || rm -rf \"\$pgpass_dir\"' EXIT"$'\n'
STAMPLINE="printf 'postgres_backup_last_success_timestamp_seconds 0\\n' > \"\$prom_tmp\""$'\n'
# -- ordering: the stamp is the LAST thing, and only the real command line counts
bkm "backup.sh: a stamp written BEFORE the dump" "BK-ORDER" "$BS" "$TRAP" "$TRAP$STAMPLINE"
bkm "backup.sh: an early stamp, then a decoy echo of the metric after the dump (the decoy must not rescue it)" "BK-ORDER" "$BS" "$TRAP" "$TRAP$STAMPLINE" 'mv "$dump_tmp" "$dump_final"' $'mv "$dump_tmp" "$dump_final"\necho postgres_backup_last_success_timestamp_seconds'
bkm "backup.sh: the verification (pg_restore --list) moved AFTER the stamp" "BK-ORDER" "$BS" $'echo "backup.sh: wrote $dump_final ($entries entries) and the stamp"' $'echo "backup.sh: wrote $dump_final ($entries entries) and the stamp"\npg_restore --list "$dump_final" >/dev/null'
bkm "backup.sh: umask 077 removed" "BK-UMASK" "$BS" $'umask 077\n' ''
DUMPL='pg_dump --format=custom --lock-wait-timeout=60s --no-owner --no-password --file="$dump_tmp"'
bkm "backup.sh: a SECOND real dump line (exactly one is allowed)" "BK-DUMP: want exactly one" "$BS" "$DUMPL"$'\n' "$DUMPL"$'\n'"$DUMPL"$'\n'
bkm "backup.sh: the dump flag --lock-wait-timeout dropped" "BK-DUMP" "$BS" " --lock-wait-timeout=60s" ""
bkm "backup.sh: the real dump command renamed (a variable holding the text is no dump)" "BK-DUMP" "$BS" 'pg_dump --format=custom' $'dumpcmd="pg_dump --format=custom --lock-wait-timeout=60s --file=$dump_tmp"\npg_dumpx --format=custom'
bkm "backup.sh: the dump written straight to its final name" "BK-DUMP" "$BS" '--file="$dump_tmp"' '--file="$dump_final"'
bkm "backup.sh: the archive is never renamed from its temporary name" "BK-RENAME" "$BS" $'mv "$dump_tmp" "$dump_final"\n' ''
bkm "backup.sh: the stamp is never moved into place" "BK-MV" "$BS" $'mv "$prom_tmp" "$prom_final"\n' ''
bkm "backup.sh: the non-empty check of the archive removed" "BK-VERIFY" "$BS" '[ -s "$dump_tmp" ] ||' 'true ||'
bkm "backup.sh: a heredoc added (a place a decoy could hide)" "BK-HEREDOC" "$BS" $'trap ' $'cat <<EOF >/dev/null\nEOF\ntrap '
# decoys: none of these may satisfy or break the checks
bkg "a comment holding the stamp write before the dump" "$BS" "$TRAP" "$TRAP# postgres_backup_last_success_timestamp_seconds > \"\$prom_tmp\""$'\n'
bkg "an echo of the metric name (no redirect) before the dump" "$BS" "$TRAP" "${TRAP}echo postgres_backup_last_success_timestamp_seconds"$'\n'
bkg "a pg_dump --version probe before the real dump" "$BS" "$TRAP" "${TRAP}pg_dump --version >/dev/null"$'\n'
bkg "a trailing comment on the dump line naming a password" "$BS" '--file="$dump_tmp"' '--file="$dump_tmp" # password is in PGPASSWORD, not here'
# -- the 0644 mode
bkm "backup.sh: chmod 0644 removed" "BK-CHMOD" "$BS" $'chmod 0644 "$prom_tmp"\n' ''
bkm "backup.sh: chmod 0644 moved into a comment" "BK-CHMOD" "$BS" 'chmod 0644 "$prom_tmp"' '# chmod 0644 "$prom_tmp"'
bkm "backup.sh: the stamp made 0600 (the collector, another uid, could not read it)" "BK-CHMOD" "$BS" 'chmod 0644 "$prom_tmp"' 'chmod 0600 "$prom_tmp"'
bkm "backup.sh: chmod after the move (the stamp is briefly unreadable and the mv is not last)" "BK-MV" "$BS" $'chmod 0644 "$prom_tmp"\nmv "$prom_tmp" "$prom_final"' $'mv "$prom_tmp" "$prom_final"\nchmod 0644 "$prom_tmp"'
bkm "backup.sh: the stamp written without the newline" "BK-STAMP" "$BS" 'timestamp_seconds %s\n'"'" 'timestamp_seconds %s'"'"
# -- the password never in argv
bkm "backup.sh: the password on the dump command line (URI)" "BK-ARGV" "$BS" '--file="$dump_tmp"' '--file="$dump_tmp" --dbname="postgresql://app_backup:$PGPASSWORD@db/app"'
bkm "backup.sh: the password on the dump command line (keyword string)" "BK-ARGV" "$BS" '--file="$dump_tmp"' '--file="$dump_tmp" "dbname=app password=$PGPASSWORD"'
# -- the password never in the environment (PGPASSFILE on a 0600 file in a private directory, removed by the trap)
bkm "backup.sh: PGPASSWORD reintroduced (the password in the environment)" "BK-ENV" "$BS" 'export PGPASSFILE' $'export PGPASSFILE\nPGPASSWORD=x\nexport PGPASSWORD'
bkm "backup.sh: the PGPASSFILE export dropped" "BK-ENV" "$BS" $'export PGPASSFILE\n' ''
bkm "backup.sh: the password directory made without mktemp -d" "BK-ENV" "$BS" 'pgpass_dir="$(mktemp -d)"' 'pgpass_dir=/tmp/pgpass'
bkm "backup.sh: the exit trap no longer removes the password directory" "BK-ENV" "$BS" '; [ -z "$pgpass_dir" ] || rm -rf "$pgpass_dir"' ''
# -- roles.sql
bkm "roles.sql: app_backup given REPLICATION" "BK-ROLE" "$BR" 'ALTER ROLE app_backup LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION' 'ALTER ROLE app_backup LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE REPLICATION'
bkm "roles.sql: a write grant to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT INSERT ON ALL TABLES IN SCHEMA app TO app_backup;'
bkm "roles.sql: CREATE on schema app granted to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT CREATE ON SCHEMA app TO app_backup;'
bkm "roles.sql: pg_write_all_data granted to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT pg_write_all_data TO app_backup;'
bkm "roles.sql: pg_read_all_data (reads pg_authid) granted to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT pg_read_all_data TO app_backup;'
bkm "roles.sql: pg_monitor granted to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT pg_monitor TO app_backup;'
bkm "roles.sql: default privileges for new tables given INSERT to app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT INSERT ON TABLES TO app_backup;'
bkm "roles.sql: SELECT on the tables moved into a comment" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL TABLES IN SCHEMA app TO app_backup;' '-- GRANT SELECT ON ALL TABLES IN SCHEMA app TO app_backup;'
bkm "roles.sql: the owner's default privileges for sequences dropped (a later sequence is undumpable)" "BK-GRANT" "$BR" $'ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app\n  GRANT SELECT ON SEQUENCES TO app_backup;\n' ''
bkm "roles.sql: USAGE on schema app not granted to app_backup" "BK-GRANT" "$BR" 'GRANT USAGE ON SCHEMA app TO app_rw, app_ro, app_backup;' 'GRANT USAGE ON SCHEMA app TO app_rw, app_ro;'
bkm "roles.sql: the statement_timeout of app_backup moved into a comment" "BK-LIMIT" "$BR" 'ALTER ROLE app_backup SET statement_timeout = 0;' '-- ALTER ROLE app_backup SET statement_timeout = 0;'
bkm "roles.sql: the lock_timeout of app_backup lowered" "BK-LIMIT" "$BR" 'ALTER ROLE app_backup SET lock_timeout = 0;' "ALTER ROLE app_backup SET lock_timeout = '5s';"
bkm "roles.sql: the idle_in_transaction limit of app_backup not zero" "BK-LIMIT" "$BR" 'ALTER ROLE app_backup SET idle_in_transaction_session_timeout = 0;' "ALTER ROLE app_backup SET idle_in_transaction_session_timeout = '5min';"
bkm "roles.sql: transaction_timeout added to the migrator" "BK-LIMIT" "$BR" "ALTER ROLE app_migrator SET lock_timeout = '5s';" $'ALTER ROLE app_migrator SET lock_timeout = \'5s\';\nALTER ROLE app_migrator SET transaction_timeout = \'1min\';'
bkm "roles.sql: the backup password asked before the monitor's (order contract with 10-roles.sh)" "BK-PASSWORD-ORDER" "$BR" $'\\password app_monitor\n\\password app_backup\n' $'\\password app_backup\n\\password app_monitor\n'
bkm "10-roles.sh: the backup secret dropped from names=" "BK-PASSWORD-ORDER" "bootstrap/10-roles.sh" ' db_backup_password"' '"'
bkg "a write grant that exists only in a comment" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\n-- GRANT INSERT ON ALL TABLES IN SCHEMA app TO app_backup;'
bkm "roles.sql: a grant to app_backup inside a DO block" "BK-DOLLAR" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nDO $$ BEGIN EXECUTE \'GRANT INSERT ON ALL TABLES IN SCHEMA app TO app_backup\'; END $$;'
bkm "roles.sql: ALTER GROUP app_rw ADD USER app_backup (membership in a writing role)" "BK-STATEMENT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nALTER GROUP app_rw ADD USER app_backup;'
bkm "roles.sql: GRANT app_rw TO app_backup" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT app_rw TO app_backup;'
bkm "roles.sql: a grant in upper case (APP_BACKUP)" "BK-GRANT" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nGRANT INSERT ON ALL TABLES IN SCHEMA app TO APP_BACKUP;'
bkm "20-extensions.sql: a write grant to app_backup" "BK-SQLFILES" "bootstrap/20-extensions.sql" 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements;' $'CREATE EXTENSION IF NOT EXISTS pg_stat_statements;\nGRANT INSERT ON ALL TABLES IN SCHEMA app TO app_backup;'
bkm "30-timescaledb.sql: a write grant added beside the allowlisted ones" "BK-SQLFILES" "bootstrap/timescale/30-timescaledb.sql" "      EXECUTE format('GRANT USAGE ON SCHEMA %I TO app_backup', s);" $'      EXECUTE format(\'GRANT USAGE ON SCHEMA %I TO app_backup\', s);\n      EXECUTE format(\'GRANT INSERT ON ALL TABLES IN SCHEMA %I TO app_backup\', s);'
bkg "a grant to app_backup that exists only in a comment of 20-extensions.sql" "bootstrap/20-extensions.sql" 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements;' $'CREATE EXTENSION IF NOT EXISTS pg_stat_statements;\n-- GRANT INSERT ON ALL TABLES IN SCHEMA app TO app_backup;'
bkm "roles.sql: ALTER ROLE app_backup SET role = pg_read_all_data (the predefined-role check, alone, must see it)" "BK-PGROLE" "$BR" 'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;' $'GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO app_backup;\nALTER ROLE app_backup SET role = pg_read_all_data;'
# -- compose.yml
bkm "compose.yml: the backup service's secret dropped" "BK-SECRETS" "$BY" $'    secrets:\n      - db_backup_password\n    volumes:\n      - ${DB_BACKUP_DIR' $'    volumes:\n      - ${DB_BACKUP_DIR'
bkm "compose.yml: the superuser secret added to the backup service" "BK-SECRETS" "$BY" $'    secrets:\n      - db_backup_password\n    volumes:\n      - ${DB_BACKUP_DIR' $'    secrets:\n      - db_backup_password\n      - db_superuser_password\n    volumes:\n      - ${DB_BACKUP_DIR'
bkm "compose.yml: the backup secret not mounted into the db service" "BK-SECRETS" "$BY" $'      - db_monitor_password\n      - db_backup_password\n    volumes:' $'      - db_monitor_password\n    volumes:'
bkm "compose.yml: the backup service without its profile" "BK-COMPOSE" "$BY" '    profiles: ["backup"]' '    restart: "no"'
bkm "compose.yml: the backup service's secret only in a comment" "BK-SECRETS" "$BY" $'    secrets:\n      - db_backup_password\n    volumes:\n      - ${DB_BACKUP_DIR' $'    secrets:\n      # - db_backup_password\n    volumes:\n      - ${DB_BACKUP_DIR'
sect "CI wiring (db-ci-wired.sh)"
# ---- 5b. the CI job `db` really installs PyYAML and pre-pulls before `make db-test`, with time to finish -----
# db-ci-wired.sh on the repo's workflow, then on scratch copies of it with one step broken (PAIRED: the
# untouched copy must be green), and mutants of db-ci-wired.sh itself against workflows it must refuse.
ciwired="$scripts/db-ci-wired.sh"; workflow="$scripts/../../../../.github/workflows/pr.yaml"
ciw() { bash "$ciwired" "$1" >/dev/null 2>&1; }          # green = the workflow is wired
if [[ -r $workflow ]]; then
  defer expect_ok "CI: job db is wired (make db-test, PyYAML install and image pre-pull before it, timeout >= 10)" ciw "$workflow"
  WFA="$tmp/wf-nopyyaml.yaml"; WFB="$tmp/wf-pyyaml-late.yaml"; WFC="$tmp/wf-noprepull.yaml"; WFD="$tmp/wf-short.yaml"
  cp "$workflow" "$WFA"; replace_in "$WFA" "python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt" "true" || flunk "CI scenario: no-PyYAML copy"
  LATEPIP=$'        run: make db-test\n\n      - name: late PyYAML\n        if: steps.changed.outputs.run == \'true\'\n        run: |\n          python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt\n'
  cp "$workflow" "$WFB"; replace_in "$WFB" "python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt" "true" && replace_in "$WFB" $'        run: make db-test\n' "$LATEPIP" || flunk "CI scenario: late-PyYAML copy"
  cp "$workflow" "$WFC"; replace_in "$WFC" 'docker pull --quiet "$image@$digest"' 'true' || flunk "CI scenario: no-prepull copy"
  cp "$workflow" "$WFD"; replace_in "$WFD" $'    timeout-minutes: 10\n    steps:\n      # `db` cannot' $'    timeout-minutes: 5\n    steps:\n      # `db` cannot' || flunk "CI scenario: short-timeout copy"
  vmut "CI: the PyYAML install step removed from job db" "$workflow" "python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt" "true" ciw
  # the pre-pull must also pull the plain postgres ref (the scrape test starts it on both legs)
  vmut "CI: the postgres ref dropped from the db pre-pull" "$workflow" '"$d/image.lock postgres" ' '' ciw
  vmut "CI: the image pre-pull removed from job db" "$workflow" 'docker pull --quiet "$image@$digest"' 'true' ciw
  vmut "CI: job db timeout lowered below 10 minutes" "$workflow" $'    timeout-minutes: 10\n    steps:\n      # `db` cannot' $'    timeout-minutes: 5\n    steps:\n      # `db` cannot' ciw
  ciw_refuses() { ! bash "$1" "$2" >/dev/null 2>&1; }   # SCRIPT WORKFLOW: the script must refuse
  defer expect_ok "CI: the PyYAML install moved after the make db-test step is refused" ciw_refuses "$ciwired" "$WFB"
  vmut "db-ci-wired: the PyYAML requirement removed" "$ciwired" 'if not before(lambda l: PIP.match(l)):' 'if False:' ciw_refuses "$WFA"
  vmut "db-ci-wired: the PyYAML-before-db-test order removed" "$ciwired" 'steps[:first]' 'steps' ciw_refuses "$WFB"
  vmut "db-ci-wired: the pre-pull requirement removed" "$ciwired" 'if not before(lambda l: re.match(r"docker\s+pull\b", l)):' 'if False:' ciw_refuses "$WFC"
  vmut "db-ci-wired: the timeout requirement removed" "$ciwired" 'or tm < 10:' 'or tm < 0:' ciw_refuses "$WFD"
  # fourth review: a line that merely MENTIONS pip install, and a step that is switched off by another `if`
  PIPL="python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt"
  PIPSTEP=$'name: python + PyYAML (parity-check.sh parses YAML)\n        if: steps.changed.outputs.run == \'true\'\n'
  PULLSTEP=$'name: pre-pull the observability images\n        if: steps.changed.outputs.run == \'true\'\n'
  WFE="$tmp/wf-echo-pip.yaml"; WFF="$tmp/wf-pip-if-false.yaml"; WFG="$tmp/wf-pull-coe.yaml"; WFH="$tmp/wf-echo-pull.yaml"; WFI="$tmp/wf-sudo-pip.yaml"
  cp "$workflow" "$WFE"; replace_in "$WFE" "$PIPL" "echo pip install PyYAML" || flunk "CI scenario: echo-pip copy"
  cp "$workflow" "$WFF"; replace_in "$WFF" "$PIPSTEP" $'name: python + PyYAML (parity-check.sh parses YAML)\n        if: ${{ 1 == 2 }}\n' || flunk "CI scenario: pip-if-false copy"
  cp "$workflow" "$WFG"; replace_in "$WFG" "$PULLSTEP" "$PULLSTEP"$'        continue-on-error: true\n' || flunk "CI scenario: pull-continue-on-error copy"
  cp "$workflow" "$WFH"; replace_in "$WFH" 'docker pull --quiet "$image@$digest"' 'echo docker pull --quiet "$image@$digest"' || flunk "CI scenario: echo-pull copy"
  cp "$workflow" "$WFI"; replace_in "$WFI" "$PIPL" "sudo pip install PyYAML" || flunk "CI scenario: sudo-pip copy"
  defer expect_ok "CI: a workflow whose PyYAML line is 'sudo pip install PyYAML' is still wired" ciw "$WFI"
  defer expect_ok "CI: 'echo pip install PyYAML' is refused" ciw_refuses "$ciwired" "$WFE"
  defer expect_ok "CI: a PyYAML step with an 'if' other than the db-test step's is refused" ciw_refuses "$ciwired" "$WFF"
  defer expect_ok "CI: a pre-pull step with continue-on-error: true is refused" ciw_refuses "$ciwired" "$WFG"
  defer expect_ok "CI: 'echo docker pull' is refused" ciw_refuses "$ciwired" "$WFH"
  vmut "db-ci-wired: pip install matched as a substring (echo pip install PyYAML passes)" "$ciwired" 'if not before(lambda l: PIP.match(l)):' 'if not before(lambda l: "pip install" in l and "PyYAML" in l):' ciw_refuses "$WFE"
  vmut "db-ci-wired: the same-if requirement removed (if: 1 == 2 passes)" "$ciwired" ' and s.get("if") == test_if' '' ciw_refuses "$WFF"
  vmut "db-ci-wired: continue-on-error of the pre-steps ignored" "$ciwired" 'not soft(s.get("continue-on-error")) and s.get("if") == test_if' 's.get("if") == test_if' ciw_refuses "$WFG"
  vmut "db-ci-wired: docker pull matched as a substring (echo docker pull passes)" "$ciwired" 'if not before(lambda l: re.match(r"docker\s+pull\b", l)):' 'if not before(lambda l: "docker pull" in l):' ciw_refuses "$WFH"
  # fifth review: a `make db-test` that cannot fail the job must not pass the pin (each copy is judged refused)
  DBRUN=$'        run: make db-test\n'; STEPIF=$'        if: steps.changed.outputs.run == \'true\'\n'
  cw() { # NAME OLD NEW: a copy of the workflow with one edit; sets CWF
    CWF="$tmp/wf-$1.yaml"; cp "$workflow" "$CWF"; replace_in "$CWF" "$2" "$3" || flunk "CI scenario: $1 copy"
  }
  cw setplus "$DBRUN" $'        run: |\n          set +e\n          make db-test\n          exit 0\n'; W1="$CWF"
  cw shell "$DBRUN" $'        shell: true {0}\n        run: make db-test\n'; W2="$CWF"
  cw workdir "$DBRUN" $'        working-directory: /tmp\n        run: make db-test\n'; W3="$CWF"
  cw second "$DBRUN" "$DBRUN"$'\n      - name: again\n        if: steps.changed.outputs.run == \'true\'\n        run: make db-test || true\n'; W4="$CWF"
  cw jobif $'  db:\n    runs-on: ubuntu-latest\n' $'  db:\n    if: ${{ always() && false }}\n    runs-on: ubuntu-latest\n'; W5="$CWF"
  cw stepif "$STEPIF" $'        if: always() && false\n'; W6="$CWF"
  cw typespip "$PIPL" "python3 -m pip install --quiet types-PyYAML"; W7="$CWF"
  cw dryrun "$PIPL" "python3 -m pip install --quiet --dry-run --require-hashes --only-binary=:all: -r ci/pyyaml-requirements.txt"; W8="$CWF"
  cw piportrue "$PIPL" "pip install PyYAML || true"; W9="$CWF"
  defer expect_ok "CI: 'set +e' / make db-test / 'exit 0' in one run block is refused" ciw_refuses "$ciwired" "$W1"
  defer expect_ok "CI: 'shell: true {0}' on the db-test step is refused" ciw_refuses "$ciwired" "$W2"
  defer expect_ok "CI: working-directory on the db-test step is refused" ciw_refuses "$ciwired" "$W3"
  defer expect_ok "CI: a second step running 'make db-test || true' is refused" ciw_refuses "$ciwired" "$W4"
  defer expect_ok "CI: job-level 'if: always() && false' is refused" ciw_refuses "$ciwired" "$W5"
  defer expect_ok "CI: db-test step 'if: always() && false' is refused" ciw_refuses "$ciwired" "$W6"
  defer expect_ok "CI: 'types-PyYAML' is not PyYAML" ciw_refuses "$ciwired" "$W7"
  defer expect_ok "CI: 'pip install --dry-run' is refused" ciw_refuses "$ciwired" "$W8"
  defer expect_ok "CI: 'pip install PyYAML || true' is refused" ciw_refuses "$ciwired" "$W9"
  vmut "db-ci-wired: the exact-run rule back to 'a line of the block'" "$ciwired" 'if hits[0]["run"].rstrip() != "make db-test":' 'if "make db-test" not in [l.strip() for l in hits[0]["run"].splitlines()]:' ciw_refuses "$W1"
  vmut "db-ci-wired: the shell / working-directory rule removed" "$ciwired" '    if key not in STEP_KEYS:' '    if False:' ciw_refuses "$W2"
  vmut "db-ci-wired: the job-if rule removed" "$ciwired" '    if key not in JOB_KEYS:' '    if False:' ciw_refuses "$W5"
  vmut "db-ci-wired: the step-if allow-list removed" "$ciwired" 'if "if" in hits[0] and hits[0]["if"] != STEP_IF:' 'if False:' ciw_refuses "$W6"
  vmut "db-ci-wired: the pip pattern loosened to a substring (types-PyYAML passes)" "$ciwired" 'if not before(lambda l: PIP.match(l)):' 'if not before(lambda l: "pip install" in l and "PyYAML" in l):' ciw_refuses "$W7"
  # sixth review: ALLOW-LISTS of keys at step, job and workflow level (anything that changes how `make` runs is refused)
  ciw_names() { local o; o="$(bash "$1" "$2" 2>&1)"; [[ $? == 1 && $o == *"$3"* ]]; }   # SCRIPT WORKFLOW KEY: refused, naming KEY
  JOBHEAD=$'  db:\n    runs-on: ubuntu-latest\n'; PYLINE=$'          python3 -c "import yaml; print(\'PyYAML\', yaml.__version__)"\n'
  cw senv_n "$DBRUN" $'        env:\n          MAKEFLAGS: -n\n        run: make db-test\n'; S1="$CWF"
  cw senv_k "$DBRUN" $'        env:\n          MAKEFLAGS: -k\n        run: make db-test\n'; S2="$CWF"
  cw senv_shell "$DBRUN" $'        env:\n          SHELL: /bin/true\n        run: make db-test\n'; S3="$CWF"
  cw senv_path "$DBRUN" $'        env:\n          PATH: /tmp/fake:/usr/bin\n        run: make db-test\n'; S4="$CWF"
  JOBENV=$'    env:\n      DB_VARIANT: ${{ matrix.variant }}\n'   # the pinned job env (the legs); a second key on it is refused
  cw jenv "$JOBENV" "$JOBENV"$'      MAKEFLAGS: -n\n'; S5="$CWF"
  cw wenv $'name: PR\non:' $'name: PR\nenv:\n  MAKEFLAGS: -n\non:'; S6="$CWF"
  cw jdef "$JOBHEAD" "$JOBHEAD"$'    defaults:\n      run:\n        shell: true {0}\n'; S7="$CWF"
  cw wdef $'name: PR\non:' $'name: PR\ndefaults:\n  run:\n    shell: true {0}\non:'; S8="$CWF"
  cw ghenv "$PYLINE" "$PYLINE"$'          echo MAKEFLAGS=-n >> "$GITHUB_ENV"\n'; S9="$CWF"
  cw ghpath "$PYLINE" "$PYLINE"$'          echo /tmp/fake >> "$GITHUB_PATH"\n'; S10="$CWF"
  cw container "$JOBHEAD" "$JOBHEAD"$'    container: alpine\n'; S11="$CWF"
  cw needs "$JOBHEAD" "$JOBHEAD"$'    needs: [lint]\n'; S12="$CWF"
  cw strategy 'variant: [plain, timescale]' 'variant: [plain]'; S13="$CWF"   # a leg missing: the variant stops being tested
  cw failfast $'      fail-fast: false\n      matrix:\n        variant:' $'      fail-fast: true\n      matrix:\n        variant:'; S13B="$CWF"
  cw novariant $'    env:\n      DB_VARIANT: ${{ matrix.variant }}\n' ''; S13C="$CWF"   # without DB_VARIANT every leg runs both variants
  cw prestepshell "$PYLINE" "$PYLINE"$'        shell: true {0}\n'; S14="$CWF"   # a key of a preceding step outside the allow-list
  cw stepuses "$DBRUN" $'        uses: ./x\n        run: make db-test\n'; S15="$CWF"
  cw stepcoe "$DBRUN" $'        continue-on-error: false\n        run: make db-test\n'; S16="$CWF"
  cw prestepenv "$PYLINE" "$PYLINE"$'        env:\n          MAKEFLAGS: -n\n'; S17="$CWF"
  defer expect_ok "CI: step env MAKEFLAGS=-n (make prints and runs nothing) is refused, naming env" ciw_names "$ciwired" "$S1" '`env`'
  defer expect_ok "CI: step env MAKEFLAGS=-k is refused" ciw_names "$ciwired" "$S2" '`env`'
  defer expect_ok "CI: step env SHELL=/bin/true is refused" ciw_names "$ciwired" "$S3" '`env`'
  defer expect_ok "CI: step env PATH=... is refused" ciw_names "$ciwired" "$S4" '`env`'
  defer expect_ok "CI: job-level env is refused, naming env" ciw_names "$ciwired" "$S5" '`env`'
  defer expect_ok "CI: workflow-level env is refused, naming env" ciw_names "$ciwired" "$S6" '`env`'
  defer expect_ok "CI: job-level defaults.run.shell is refused, naming defaults" ciw_names "$ciwired" "$S7" '`defaults`'
  defer expect_ok "CI: workflow-level defaults.run.shell is refused, naming defaults" ciw_names "$ciwired" "$S8" '`defaults`'
  defer expect_ok "CI: a preceding step writing MAKEFLAGS=-n to GITHUB_ENV is refused" ciw_names "$ciwired" "$S9" 'GITHUB_ENV'
  defer expect_ok "CI: a preceding step writing to GITHUB_PATH is refused" ciw_names "$ciwired" "$S10" 'GITHUB_PATH'
  defer expect_ok "CI: job container is refused" ciw_names "$ciwired" "$S11" '`container`'
  defer expect_ok "CI: job needs is refused" ciw_names "$ciwired" "$S12" '`needs`'
  defer expect_ok "CI: a db matrix missing a leg is refused, naming strategy" ciw_names "$ciwired" "$S13" '`strategy`'
  defer expect_ok "CI: a db matrix with fail-fast on is refused, naming strategy" ciw_names "$ciwired" "$S13B" '`strategy`'
  defer expect_ok "CI: a db job without the DB_VARIANT env is refused, naming env" ciw_names "$ciwired" "$S13C" '`env`'
  vmut "db-ci-wired: the matrix pin removed (a leg missing passes)" "$ciwired" 'if job.get("strategy") != DB_STRATEGY:' 'if False:' ciw_refuses "$S13"
  vmut "db-ci-wired: the job env pin removed (DB_VARIANT missing passes)" "$ciwired" 'if job.get("env") != DB_ENV:' 'if False:' ciw_refuses "$S13C"
  defer expect_ok "CI: a key outside the allow-list on a preceding step (shell) is refused" ciw_names "$ciwired" "$S14" '`shell`'
  defer expect_ok "CI: uses on the db-test step is refused" ciw_names "$ciwired" "$S15" '`uses`'
  defer expect_ok "CI: continue-on-error (even false) on the db-test step is refused" ciw_names "$ciwired" "$S16" '`continue-on-error`'
  defer expect_ok "CI: a preceding step env that names MAKEFLAGS is refused" ciw_names "$ciwired" "$S17" 'MAKEFLAGS'
  vmut "db-ci-wired: the step key allow-list removed" "$ciwired" '    if key not in STEP_KEYS:' '    if False:' ciw_names "$S1" '`env`'
  vmut "db-ci-wired: the job env pin removed (job env MAKEFLAGS next to DB_VARIANT)" "$ciwired" 'if job.get("env") != DB_ENV:' 'if False:' ciw_names "$S5" '`env`'
  vmut "db-ci-wired: the job key allow-list removed (container)" "$ciwired" '    if key not in JOB_KEYS:' '    if False:' ciw_names "$S11" '`container`'
  vmut "db-ci-wired: the workflow env/defaults rule removed (env)" "$ciwired" 'for key in ("env", "defaults"):' 'for key in ():' ciw_names "$S6" '`env`'
  vmut "db-ci-wired: the workflow env/defaults rule removed (defaults)" "$ciwired" 'for key in ("env", "defaults"):' 'for key in ():' ciw_names "$S8" '`defaults`'
  vmut "db-ci-wired: the GITHUB_ENV rule removed" "$ciwired" 'if any("GITHUB_ENV" in l or "GITHUB_PATH" in l for l in lines_of(s)):' 'if False:' ciw_names "$S9" 'GITHUB_ENV'
  vmut "db-ci-wired: the preceding-step key allow-list removed" "$ciwired" '        if key not in PRE_KEYS:' '        if False:' ciw_names "$S14" '`shell`'
  vmut "db-ci-wired: the preceding-step env name rule removed" "$ciwired" '        if BAD_ENV.match(str(k)):' '        if False:' ciw_names "$S17" 'MAKEFLAGS'
  # seventh review: the step that decides whether the gate runs is PINNED by equality (id, env, whole run);
  # three one-line edits used to leave rc 0 with db-test never running. And that step must run BEFORE the gate.
  WCA="$tmp/wf-changed-false.yaml"; WCB="$tmp/wf-changed-path.yaml"; WCC="$tmp/wf-changed-id.yaml"; WCD="$tmp/wf-changed-late.yaml"
  cp "$workflow" "$WCA"; replace_in "$WCA" 'echo "run=true" >> "$GITHUB_OUTPUT"' 'echo "run=false" >> "$GITHUB_OUTPUT"' || flunk "CI scenario: always-false copy"
  cp "$workflow" "$WCB"; replace_in "$WCB" 'prod-new/modules/db-postgres/|Makefile' 'prod-new/module/db-postgres/|Makefile' || flunk "CI scenario: path-typo copy"
  cp "$workflow" "$WCC"; replace_in "$WCC" '        id: changed' '        id: chg' || flunk "CI scenario: renamed-id copy"
  CHB="$(cat "$workflow"; printf x)"; CHB="${CHB%x}"
  CHST=$'      - name: did the database module change?\n'; CHEN=$'      # `make db-test` starts'
  CHPRE="${CHB%%"$CHST"*}"; CHREST="${CHB#*"$CHST"}"; CHUNK="$CHST${CHREST%%"$CHEN"*}"; CHAFTER="$CHEN${CHREST#*"$CHEN"}"
  CHGATE=$'        run: make db-test\n'; CHMOV="$CHPRE$CHAFTER"; CHREP="$CHGATE"$'\n'"$CHUNK"; sub1_ "$CHMOV" "$CHGATE" "$CHREP"; CHMOV=$REPLY
  printf '%s' "$CHMOV" > "$WCD"
  [[ $CHMOV != "$CHB" && $CHMOV == *"$CHGATE"*"$CHST"* ]] || flunk "CI scenario: late change-detection copy was not built"
  WCE="$tmp/wf-changed-twice.yaml"; printf '%s' "$CHPRE$CHUNK$CHUNK$CHAFTER" > "$WCE"
  [[ $CHPRE$CHUNK$CHUNK$CHAFTER != "$CHB" && $(grep -c '^        id: changed$' "$WCE") == 2 ]] || flunk "CI scenario: two-steps-with-id-changed copy was not built"
  defer expect_ok "CI: two steps with id changed are refused (the output read would be ambiguous)" ciw_names "$ciwired" "$WCE" 'exactly one step with id `changed` (found 2)'
  vmut "db-ci-wired: the one-step-with-that-id rule removed (two steps with id changed pass)" "$ciwired" 'if len(cands) != 1:' 'if False:' ciw_refuses "$WCE"
  defer expect_ok "CI: a change-detection step that always writes run=false is refused, naming the step" ciw_names "$ciwired" "$WCA" "differs from the pinned text"
  defer expect_ok "CI: a change-detection path filter with a typo is refused, naming the step" ciw_names "$ciwired" "$WCB" "did the database module change?"
  defer expect_ok "CI: a renamed change-detection id is refused" ciw_names "$ciwired" "$WCC" 'exactly one step with id `changed`'
  defer expect_ok "CI: the change-detection step placed after the gate is refused" ciw_refuses "$ciwired" "$WCD"
  vmut "db-ci-wired: the change-detection equality pin removed (always-false passes)" "$ciwired" 'if {k: v for k, v in _ch.items() if k != "name"} != CHANGED_PIN:' 'if False:' ciw_refuses "$WCA"
  vmut "db-ci-wired: the change-detection equality pin removed (path typo passes)" "$ciwired" 'if {k: v for k, v in _ch.items() if k != "name"} != CHANGED_PIN:' 'if False:' ciw_refuses "$WCB"
  vmut "db-ci-wired: the gate-if-reads-that-step rule removed (a late change-detection step passes)" "$ciwired" '    if (_ref and _ref != [CHANGED_ID]) or cands[0] > first:' '    if False:' ciw_refuses "$WCD"
else flunk "CI wiring pin" "cannot read $workflow"; fi

sect "no PGPASSWORD in a shipped file"
# STATIC RULE: no file of the module names the environment variable PGPASSWORD (assignment, `export`, `docker -e`, or prose that
# tells an adopter to do it): a process environment is readable (/proc/PID/environ, `docker inspect`, an env dump in a log) and
# argv is readable by `ps`. A password reaches a client through a 0600 PGPASSFILE in a private directory. The ONLY exemption is
# this selftest, which has to NAME the token to prove the rule (exact path, not a basename or a glob). NOT covered: a variable
# that is built up to the name at run time, and a client that takes the password from a different channel (a URI on argv is
# BK-ARGV's rule for backup.sh only).
PGW_EXEMPT="scripts/tests/db-observability-selftest.sh"
pgw_scan() { # DIR: one line per non-exempt file under DIR that names PGPASSWORD (grep -I skips binaries)
  local p
  while IFS= read -r p; do
    p="${p#./}"
    [[ " $PGW_EXEMPT " == *" $p "* ]] || echo "PGW-ENV: $p names PGPASSWORD (use a 0600 PGPASSFILE in a private directory; the environment and argv are readable)"
  done < <(cd "$1" && grep -rIl --exclude-dir=.git 'PGPASSWORD' . | sort)
}
pgw_out="$(pgw_scan "$modroot")"
if [[ -z $pgw_out ]]; then pass "no shipped file of the module names PGPASSWORD (only $PGW_EXEMPT is exempt)"; else flunk "PGPASSWORD in a shipped file" "$(tr '\n' ' ' <<<"$pgw_out")"; fi
pgw_t="$tmp/pgw"; mkdir -p "$pgw_t/db/bootstrap" "$pgw_t/scripts/tests" "$pgw_t/other/scripts/tests"
cp "$dbdir/bootstrap/backup.sh" "$pgw_t/db/bootstrap/backup.sh"
if [[ -z "$(pgw_scan "$pgw_t")" ]]; then pass "PGPASSWORD rule control: the real backup.sh is green"; else flunk "PGPASSWORD rule control: the real backup.sh is not green"; fi
for pgw_m in 'PGPASSWORD=x psql' 'export PGPASSWORD' 'PGPASSWORD psql' 'docker exec -e PGPASSWORD=x db psql' 'PGPASSWORD="$(cat f)" psql'; do
  cp "$dbdir/bootstrap/backup.sh" "$pgw_t/db/bootstrap/backup.sh"; printf '%s\n' "$pgw_m" >> "$pgw_t/db/bootstrap/backup.sh"
  if [[ "$(pgw_scan "$pgw_t")" == *"PGW-ENV: db/bootstrap/backup.sh"* ]]; then pass "mutation: backup.sh gains '$pgw_m' -> RED"; else flunk "mutation: backup.sh gains '$pgw_m' stayed green"; fi
done
cp "$dbdir/bootstrap/backup.sh" "$pgw_t/db/bootstrap/backup.sh"
printf 'docker compose exec db sh -c %s\n' "'PGPASSWORD=x psql'" > "$pgw_t/db/bootstrap/README.md"
if [[ "$(pgw_scan "$pgw_t")" == *"PGW-ENV: db/bootstrap/README.md"* ]]; then pass "mutation: a README telling adopters to use PGPASSWORD -> RED"; else flunk "mutation: a README naming PGPASSWORD stayed green"; fi
rm -f "$pgw_t/db/bootstrap/README.md"
echo 'PGPASSWORD=x' > "$pgw_t/scripts/tests/db-observability-selftest.sh"
if [[ -z "$(pgw_scan "$pgw_t")" ]]; then pass "the named exemption (this selftest, exact path) is green"; else flunk "the named exemption is not honoured"; fi
echo 'PGPASSWORD=x' > "$pgw_t/other/scripts/tests/db-observability-selftest.sh"
if [[ "$(pgw_scan "$pgw_t")" == *"PGW-ENV: other/scripts/tests/db-observability-selftest.sh"* ]]; then pass "the exemption is the exact path: the same basename elsewhere is RED"; else flunk "the exemption matches by basename"; fi

sect "deferred jobs (pool of ${SELFTEST_JOBS:-4})"
flush_jobs
if ((tree_git)); then
  if [[ "$(tree_status)" == "$tree0" ]]; then pass "the suite left the module's real tree unchanged (git status --porcelain --ignored)"
  else flunk "the suite changed the module's real tree" "$(diff <(printf '%s\n' "$tree0") <(tree_status) | head -n 5 | tr '\n' ' ')"; fi
else echo "NOTE the module is not in a git checkout: the unchanged-tree assertion is skipped"; fi
sect ""
echo "section timings (s, whole seconds):"
for i in "${!TN[@]}"; do printf '  %4s  %s\n' "${TT[i]}" "${TN[i]}"; done
if ((skipped > 0)); then echo "$ok ok, $bad failed, $skipped skipped"; else echo "$ok ok, $bad failed"; fi
((bad == 0))
