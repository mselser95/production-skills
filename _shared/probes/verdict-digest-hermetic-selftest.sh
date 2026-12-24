#!/usr/bin/env bash
# verdict-digest-hermetic-selftest.sh -- _shared/hooks/tests/verdict-digest.py prints the same bytes whatever the
# caller's cwd and fixture argument are, and those bytes are the golden verdict-digests.tsv.
# Found by a validator: a relative fixture dir (or one directly under a home) made the guard judge other paths.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
vd="${VD_UNDER_TEST:-$here/../hooks/tests/verdict-digest.py}"
hook="$here/../hooks/destructive-guard.py"; golden="$here/../hooks/tests/verdict-digests.tsv"
for f in "$vd" "$hook" "$golden"; do [[ -f "$f" ]] || { echo "verdict-digest-hermetic selftest: missing $f"; exit 1; }; done
probe=""
tmp="$(mktemp -d "${TMPDIR:-/tmp}/vdh-selftest.XXXXXX")"; trap 'rm -rf "$tmp" ${probe:+"$probe"}' EXIT
# Every run below (cases AND mutants) writes its scratch under $tmp via VD_TMPDIR, so /tmp is never touched, except the
# one clean real-default case, which only runs against the unmutated script. A final check proves no vd.* appeared in /tmp.
vdlist() { find -H /tmp -mindepth 1 -maxdepth 1 -name 'vd.*' 2>/dev/null | sed 's|^/tmp/||' | sort; }
before="$(vdlist)"
mkdir -p "$tmp/vdroot"; export VD_TMPDIR="$tmp/vdroot"
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
# Sanity: vdlist must SEE a real vd.* entry in /tmp (macOS /tmp is a symlink; a plain `find /tmp` lists nothing, which
# would make the final hermeticity check vacuous).
if probe="$(mktemp /tmp/vd.sanity.XXXXXX 2>/dev/null)"; then
  vd_out=$(vdlist); if grep -qxF "${probe##*/}" <<<"$vd_out"; then ok "vdlist sees a real vd.* entry in /tmp (the hermeticity check is not vacuous)"; else fail "vdlist is blind to /tmp/vd.* (symlinked /tmp?): the hermeticity check would be vacuous"; fi
else
  # HOST incapacity (the agent sandbox denies writes to /tmp): this sub-case cannot run, never counted ok; CI is Linux and must run it.
  probe=""
  if [[ ${CI:-} == true ]]; then fail "cannot create a probe entry in /tmp on a CI host"; else echo "  SKIP (host): vdlist sanity probe (/tmp is not writable here)"; fi
fi
rm -f "$probe"; probe=""
mkdir -p "$tmp/c1" "$tmp/c2/deep/er"
a=$(cd "$tmp/c1" && python3 -I "$vd" "$hook" fxrel 2>&1)             # relative fixture dir, cwd one
b=$(cd "$tmp/c2/deep/er" && python3 -I "$vd" "$hook" "$tmp/abs" 2>&1) # absolute fixture dir, another cwd
c=$(cd / && python3 -I "$vd" "$hook" fxroot 2>&1)                     # cwd is the root
[[ -n "$a" && "$a" == "$b" ]] && ok "digest identical from two cwds and two fixture arguments (relative, absolute)" || fail "digest depends on cwd or fixture dir"
[[ "$a" == "$c" ]] && ok "digest identical with cwd=/" || fail "digest differs with cwd=/"
[[ "$a" == "$(cat "$golden")" ]] && ok "digest equals the golden verdict-digests.tsv" || fail "digest differs from the golden"
rows1=$(cd "$tmp/c1" && python3 -I "$vd" "$hook" fxrel --rows 2>&1 | cut -f1-3)
rows2=$(cd "$tmp/c2" && python3 -I "$vd" "$hook" "$tmp/abs2" --rows 2>&1 | cut -f1-3)
[[ -n "$rows1" && "$rows1" == "$rows2" ]] && ok "--rows verdicts identical from two cwds" || fail "--rows output depends on cwd"
[[ ! -e "$tmp/c1/fxrel" && ! -e "$tmp/abs" ]] && ok "the fixture argument is not written to" || fail "fixture dir was written"
# The scratch dir must go on EVERY exit path. VD_TMPDIR (test seam; production default /tmp) points it at a private dir.
py=$(command -v python3); nogit="$tmp/nogit"; mkdir -p "$nogit" "$tmp/vdt-clean" "$tmp/vdt-crash" "$tmp/vdt-term"
VD_TMPDIR="$tmp/vdt-clean" "$py" -I "$vd" "$hook" x >/dev/null 2>&1
[[ -z "$(ls -A "$tmp/vdt-clean")" ]] && ok "a clean run leaves no vd.* scratch dir" || fail "a clean run leaked a scratch dir"
VD_TMPDIR="$tmp/vdt-crash" PATH="$nogit" "$py" -I "$vd" "$hook" x >/dev/null 2>&1; rc=$?
[[ $rc -ne 0 && -z "$(ls -A "$tmp/vdt-crash")" ]] && ok "a crash (git missing from PATH, rc=$rc) leaves no scratch dir" || fail "a crash leaked a scratch dir or did not crash (rc=$rc)"
printf '#!/bin/sh\nsleep 30\nexit 1\n' > "$nogit/git"; chmod +x "$nogit/git"
VD_TMPDIR="$tmp/vdt-term" PATH="$nogit:/usr/bin:/bin" "$py" -I "$vd" "$hook" x >/dev/null 2>&1 & vpid=$!
for _ in $(seq 1 50); do [[ -n "$(ls -A "$tmp/vdt-term")" ]] && break; sleep 0.1; done
seen=$(ls -A "$tmp/vdt-term"); kill -TERM "$vpid" 2>/dev/null; wait "$vpid" 2>/dev/null; rc=$?
[[ -n "$seen" && $rc -eq 143 && -z "$(ls -A "$tmp/vdt-term")" ]] && ok "SIGTERM mid-run (rc=$rc) leaves no scratch dir" || fail "SIGTERM leaked the scratch dir (seen='$seen' rc=$rc)"
# SIGHUP and SIGINT too, and a SIGINT that arrives early. sigrun SIG SCRIPT prints "<seen> <rc> <left>": was the scratch
# dir there when the signal went in, the exit code, and whether anything was left. The child is a background job of a
# non-interactive shell, so SIGINT starts out ignored there: the script must install its own handler.
sigrun() {
  local sig="$1" script="$2" d; d="$(mktemp -d "$tmp/vdt-sig.XXXXXX")"
  VD_TMPDIR="$d" PATH="$nogit:/usr/bin:/bin" "$py" -I "$script" "$hook" x >/dev/null 2>&1 & local p=$!
  for _ in $(seq 1 50); do [[ -n "$(ls -A "$d")" ]] && break; sleep 0.1; done
  local s2; s2=$(ls -A "$d" | wc -l | tr -d ' '); kill -"$sig" "$p" 2>/dev/null; wait "$p" 2>/dev/null; local r=$?
  echo "$s2 $r $(ls -A "$d" | wc -l | tr -d ' ')"; rm -rf "$d"
}
# perf: the HUP run, the 5 INT runs and the HUP mutant are independent (each owns a private scratch dir and its own child), so they run side by side as background
# jobs with a result file each; every rc is read, and the verdicts are judged in the original order. They all finish before the next case rewrites $nogit/git.
mkdir -p "$tmp/mut" "$tmp/sigres"; sed 's/signal.SIGTERM, signal.SIGHUP, signal.SIGINT/signal.SIGTERM, signal.SIGINT/' "$vd" > "$tmp/mut/verdict-digest.py"
sigjob() { sigrun "$2" "$3" > "$tmp/sigres/$1" 2>&1; echo $? > "$tmp/sigres/$1.rc"; }
sigjob hup HUP "$vd" & sigjobs=($!)
for i in 1 2 3 4 5; do sigjob "int$i" INT "$vd" & sigjobs+=($!); done
if ! cmp -s "$vd" "$tmp/mut/verdict-digest.py"; then sigjob mut HUP "$tmp/mut/verdict-digest.py" & sigjobs+=($!); fi
wait "${sigjobs[@]}"
sigget() { [[ "$(cat "$tmp/sigres/$1.rc" 2>/dev/null)" == 0 ]] && cat "$tmp/sigres/$1" || echo "(job $1 failed)"; }
res=$(sigget hup)
[[ "$res" == "1 129 0" ]] && ok "SIGHUP mid-run (rc=129) leaves no scratch dir" || fail "SIGHUP leaked the scratch dir or exited oddly ($res)"
allint=1; for i in 1 2 3 4 5; do res=$(sigget "int$i"); [[ "$res" == "1 130 0" ]] || { allint=0; echo "    run $i: $res"; }; done
[[ $allint -eq 1 ]] && ok "SIGINT mid-run (5 runs, rc=130 each) leaves no scratch dir" || fail "SIGINT leaked the scratch dir or exited oddly in some of 5 runs"
if cmp -s "$vd" "$tmp/mut/verdict-digest.py"; then fail "SIGHUP mutant did not change the script (vacuous)"
else res=$(sigget mut); [[ "$res" == "1 129 0" ]] && fail "mutant without the SIGHUP handler was NOT caught ($res)" || ok "mutation (SIGHUP handler removed) is RED: $res"; fi
# A read-only subdir must not strand the scratch dir.
ro="$tmp/vdt-ro"; mkdir -p "$ro"; printf '#!/bin/sh\nmkdir -p "$PWD/rodir/sub"; touch "$PWD/rodir/sub/f"; chmod 500 "$PWD/rodir/sub" "$PWD/rodir"; exit 1\n' > "$nogit/git"
VD_TMPDIR="$ro" PATH="$nogit:/usr/bin:/bin" "$py" -I "$vd" "$hook" x >/dev/null 2>&1
[[ -z "$(ls -A "$ro")" ]] && ok "a read-only subdir in the scratch dir is still removed" || { chmod -R u+w "$ro"; fail "a read-only subdir stranded the scratch dir"; }
# A second signal DURING cleanup must not strand the dir, and the rc stays non-zero. Handshake, not a sleep: the runner
# (seam VD_TEST_CLEANUP_MARK, only with VD_UNDER_TEST set) writes a marker when its finally starts and lingers there; the
# second signal (SIGTERM) is sent only once the marker exists, after the first (SIGINT) started the cleanup.
twosig() { # SCRIPT -> prints "<rc> <left>"
  local d m; d="$(mktemp -d "$tmp/vdt-2sig.XXXXXX")"; m="$d.mark"
  printf '#!/bin/sh\nmkdir -p "$PWD/rodir/sub"; touch "$PWD/rodir/sub/f"; chmod 500 "$PWD/rodir/sub" "$PWD/rodir"; exec sleep 8\n' > "$nogit/git"
  VD_UNDER_TEST="$1" VD_TEST_CLEANUP_MARK="$m" VD_TMPDIR="$d" PATH="$nogit:/usr/bin:/bin" "$py" -I "$1" "$hook" x >/dev/null 2>&1 & local p=$!
  for _ in $(seq 1 100); do [[ -n "$(find "$d" -mindepth 2 -maxdepth 2 -name rodir 2>/dev/null)" ]] && break; kill -0 "$p" 2>/dev/null || break; sleep 0.1; done
  kill -INT "$p"; for _ in $(seq 1 100); do [[ -e "$m" ]] && break; kill -0 "$p" 2>/dev/null || break; sleep 0.05; done
  kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null; local r=$?
  local left; left=$(find "$d" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')
  chmod -R u+w "$d" 2>/dev/null; rm -rf "$d" "$m"; echo "$r $left"
}
res=$(twosig "$vd"); rc=${res%% *}
[[ "$rc" -ne 0 && "$res" == "$rc 0" ]] && ok "SIGINT and SIGTERM together (rc=$rc) leave no scratch dir" || fail "a second signal during cleanup leaked the dir or exited 0 ($res)"
mkdir -p "$tmp/mut3"; sed 's/^    for _t in _SIGS:$/    for _t in ():/' "$vd" > "$tmp/mut3/verdict-digest.py"
if cmp -s "$vd" "$tmp/mut3/verdict-digest.py"; then fail "2-signal mutant did not change the script (vacuous)"
else res=$(twosig "$tmp/mut3/verdict-digest.py"); [[ "${res#* }" == 0 && "${res%% *}" -ne 0 ]] && fail "mutant without the second-signal guard was NOT caught ($res)" || ok "mutation (second-signal guard removed) is RED: $res"; fi
# Removal that still fails after the chmod retry: seam VD_TEST_FAIL_RMTREE, honoured only with VD_UNDER_TEST set.
rmwarn() { # SCRIPT -> prints "<rc> <warned>"
  local d; d="$(mktemp -d "$tmp/vdt-rm.XXXXXX")"; local e="$tmp/rm.err"
  VD_UNDER_TEST="$1" VD_TEST_FAIL_RMTREE=1 VD_TMPDIR="$d" "$py" -I "$1" "$hook" x >/dev/null 2>"$e"; local r=$?
  local w=0; grep -q "WARNING could not remove scratch dir .*/$(basename "$d")/vd\." "$e" && w=1
  echo "$r $w"; rm -rf "$d"
}
res=$(rmwarn "$vd")
[[ "$res" == "0 1" ]] && ok "a removal that fails after the retry prints a WARNING naming the dir, exit code unchanged" || fail "failed removal: no WARNING or rc changed ($res)"
mkdir -p "$tmp/mut2"; sed 's/^\( *\)print("verdict-digest: WARNING.*$/\1pass/' "$vd" > "$tmp/mut2/verdict-digest.py"
if cmp -s "$vd" "$tmp/mut2/verdict-digest.py"; then fail "WARNING mutant did not change the script (vacuous)"
else res=$(rmwarn "$tmp/mut2/verdict-digest.py"); [[ "$res" == "0 1" ]] && fail "mutant without the WARNING was NOT caught ($res)" || ok "mutation (WARNING removed) is RED: $res"; fi
# The real default (/tmp) path, on a clean run of the unmutated script only (a mutant must never write into /tmp).
if [[ -z "${VD_UNDER_TEST:-}" ]]; then
  d0="$(vdlist)"; env -u VD_TMPDIR "$py" -I "$vd" "$hook" x >/dev/null 2>&1; d1="$(vdlist)"
  [[ "$d0" == "$d1" ]] && ok "a clean run on the real default (/tmp) leaves no vd.* behind" || fail "the default /tmp path leaked a vd.* dir"
else ok "real-default /tmp case skipped for a mutant under test (VD_UNDER_TEST set)"; fi
after="$(vdlist)"
[[ "$before" == "$after" ]] && ok "no vd.* was created in /tmp during this selftest" || fail "vd.* appeared in /tmp during the selftest"
(( pass == 0 )) && { echo "verdict-digest-hermetic selftest: ZERO cases ran"; exit 1; }
(( bad )) && { echo "verdict-digest-hermetic selftest: $bad failure(s) of $((pass+bad)) case(s)"; exit 1; }
echo "verdict-digest-hermetic selftest: ok -- $pass case(s)"
