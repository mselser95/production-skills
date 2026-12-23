#!/usr/bin/env bash
# evidence-shard-tmp-selftest.sh -- shard_manifest (scripts/evidence-record.sh) writes its manifest through an unpredictable
# a unique temp name and an atomic mv -f, never through "$f.tmp.$$": a symlink planted at the old name must not be followed.
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Hermetic: the function is cut out of the real script and run by a scratch driver in a scratch directory. The mutant is the same
# text with the predictable name restored; it must go RED, its control (the unmutated cut) must stay green.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/evid-shard-tmp.XXXXXX") || exit 2
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-84s %s\n' "$1" "$3"
  else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }

R="$root/scripts/evidence-record.sh"
awk '/^shard_manifest\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$R" > "$T/fn.sh"
check "the function was cut out of the real script" "yes" "$([ "$(awk 'END{print NR}' "$T/fn.sh")" -ge 10 ] && echo yes || echo no)"
# the mutant: the predictable name and the plain `>` back
sed 's|^  tmp=\$(mktemp .*$|  tmp="$f.tmp.$$"|' "$T/fn.sh" > "$T/fn-mut.sh"
check "the mutant differs from the original by the name line only" "1" "$(diff "$T/fn.sh" "$T/fn-mut.sh" | grep -c '^>')"

cat > "$T/driver.sh" <<'DRV'
#!/usr/bin/env bash
# driver <fn file> <workdir> <victim or -> : plant a symlink at the OLD predictable name (this shell's pid), then write
set -u
fn=$1; wd=$2; victim=$3
source "$fn"
cd "$wd" || exit 2
mkdir -p .evidence
[ "$victim" = - ] || ln -s "$victim" ".evidence/shard-0-of-2.tsv.tmp.$$"
SUITES=(scripts/tests/a-selftest.sh scripts/tests/b-selftest.sh)
EVIDENCE_RUN_ID=rid1
shard_manifest 0 2
DRV
mkdir -p "$T/w0"; git -C "$T/w0" init -q
EXPECT=$(printf 'shard\t0\t2\trid1\tunknown\nsuite\tscripts/tests/a-selftest.sh\nsuite\tscripts/tests/b-selftest.sh\n')
run() { # <fn file> <workdir> <victim|->
  ( cd "$2" && GIT_DIR=/nonexistent bash "$T/driver.sh" "$1" "$2" "$3" ) 2>"$T/err"; echo $?; }

# normal output
rc=$(run "$T/fn.sh" "$T/w0" -)
check "normal: rc 0" "0" "$rc"
check "normal: manifest content is the header plus one suite line per suite" "$EXPECT" "$(cat "$T/w0/.evidence/shard-0-of-2.tsv")"
check "normal: no temp file is left behind" "0" "$(find "$T/w0/.evidence" -mindepth 1 ! -name 'shard-0-of-2.tsv' | wc -l | tr -d ' ')"
check "normal: the manifest follows the umask (not mktemp's 0600)" "$(printf '%03o' $((0666 & ~0$(umask))))" "$(perl -e 'printf "%03o", (stat shift)[2] & 0777' "$T/w0/.evidence/shard-0-of-2.tsv")"

# symlink planted at the old predictable name
mkdir -p "$T/w1"; git -C "$T/w1" init -q
printf 'precious\n' > "$T/outside"; cp "$T/outside" "$T/outside.orig"
rc=$(run "$T/fn.sh" "$T/w1" "$T/outside")
check "planted symlink: rc 0" "0" "$rc"
check "planted symlink: the outside file is unchanged" "same" "$(cmp -s "$T/outside" "$T/outside.orig" && echo same || echo changed)"
check "planted symlink: the manifest is still the normal output" "$EXPECT" "$(cat "$T/w1/.evidence/shard-0-of-2.tsv")"
check "planted symlink: the manifest is a regular file, not a link" "reg" "$([ -f "$T/w1/.evidence/shard-0-of-2.tsv" ] && [ ! -L "$T/w1/.evidence/shard-0-of-2.tsv" ] && echo reg || echo other)"

# failure: the directory cannot take a new file -> rc 2, nothing left behind
mkdir -p "$T/w2/.evidence"; git -C "$T/w2" init -q; chmod 500 "$T/w2/.evidence"
if [ -w "$T/w2/.evidence" ]; then check "failure: (skipped, directory stays writable for this user)" "x" "x"; check "failure: (skipped)" "x" "x"
else
  rc=$(run "$T/fn.sh" "$T/w2" -)
  check "failure: an unwritable directory returns 2" "2" "$rc"
  check "failure: nothing is left behind" "0" "$(find "$T/w2/.evidence" -mindepth 1 | wc -l | tr -d ' ')"
fi
chmod 700 "$T/w2/.evidence"

# mutation: the predictable name restored goes RED (the planted symlink is followed); its control stays green
mkdir -p "$T/w3"; git -C "$T/w3" init -q; printf 'precious\n' > "$T/outside3"; cp "$T/outside3" "$T/outside3.orig"
run "$T/fn.sh" "$T/w3" "$T/outside3" >/dev/null
check "mutation control: the unmutated cut leaves the outside file unchanged" "same" "$(cmp -s "$T/outside3" "$T/outside3.orig" && echo same || echo changed)"
mkdir -p "$T/w4"; git -C "$T/w4" init -q; printf 'precious\n' > "$T/outside4"; cp "$T/outside4" "$T/outside4.orig"
run "$T/fn-mut.sh" "$T/w4" "$T/outside4" >/dev/null
check "mutation: the predictable name restored overwrites the outside file (RED)" "changed" "$(cmp -s "$T/outside4" "$T/outside4.orig" && echo same || echo changed)"

# signals mid-write, the callers' traps, a directory destination
cat > "$T/driver2.sh" <<'DRV'
#!/usr/bin/env bash
# driver2 <fn file> <workdir> <mode> : mode = term|int (shim kills us before chmod, no prior trap), pre-term|pre-int (a prior trap
# marks), pre-exit (a prior EXIT trap must still fire and still be installed after the call), dir (destination is a directory)
set -u
fn=$1; wd=$2; mode=$3
source "$fn"
cd "$wd" || exit 2
mkdir -p .evidence
SUITES=(scripts/tests/a-selftest.sh)
EVIDENCE_RUN_ID=rid1
case "$mode" in
  term|pre-term) chmod() { kill -TERM $$; command chmod "$@"; } ;;
  int|pre-int) chmod() { kill -INT $$; command chmod "$@"; } ;;
esac
case "$mode" in
  pre-term) trap 'echo term >> "$wd/marker"' TERM ;;
  pre-int) trap 'echo int >> "$wd/marker"' INT ;;
  pre-exit) trap 'echo exit >> "$wd/marker"' EXIT ;;
  dir) mkdir .evidence/shard-0-of-1.tsv ;;
esac
shard_manifest 0 1; rc=$?
echo "rc=$rc" >> "$wd/marker"
[ "$mode" = pre-exit ] && { tp="$(trap -p EXIT)"; grep -q marker <<<"$tp" && echo kept >> "$wd/marker"; }
exit 0
DRV
# perl resets INT/TERM to the default first: a suite launched from a non-interactive `cmd &` inherits SIGINT as IGNORED, and bash cannot trap or
# re-enable a signal ignored on entry, so `kill -INT $$` would do nothing and the INT cases would measure the launcher, not shard_manifest.
sig() { # <fn file> <workdir> <mode>: the driver's own status, then its markers
  mkdir -p "$2"; git -C "$2" init -q; ( cd "$2" && GIT_DIR=/nonexistent perl -e '$SIG{INT} = $SIG{TERM} = "DEFAULT"; exec @ARGV or exit 127' bash "$T/driver2.sh" "$1" "$2" "$3" ) >/dev/null 2>"$T/err"; echo $?; }
temps() { find "$1/.evidence" -mindepth 1 -name '.shard-*' | wc -l | tr -d ' '; }
rc=$(sig "$T/fn.sh" "$T/s1" term)
check "TERM mid-write: the process still dies of TERM (143)" "143" "$rc"
check "TERM mid-write: no temp is left behind" "0" "$(temps "$T/s1")"
rc=$(sig "$T/fn.sh" "$T/s2" int)
check "INT mid-write: the process still dies of INT (130)" "130" "$rc"
check "INT mid-write: no temp is left behind" "0" "$(temps "$T/s2")"
sig "$T/fn.sh" "$T/s3" pre-term >/dev/null
check "prior TERM trap: it still fires (chained)" "term" "$(grep -x term "$T/s3/marker" | head -1)"
check "prior TERM trap: the temp is cleaned too" "0" "$(temps "$T/s3")"
sig "$T/fn.sh" "$T/s4" pre-int >/dev/null
check "prior INT trap: it still fires (chained)" "int" "$(grep -x int "$T/s4/marker" | head -1)"
check "prior INT trap: the temp is cleaned too" "0" "$(temps "$T/s4")"
sig "$T/fn.sh" "$T/s5" pre-exit >/dev/null
check "prior EXIT trap: still installed after the call, and fires at exit" "kept exit" "$(grep -xE 'kept|exit' "$T/s5/marker" | tr '\n' ' ' | sed 's/ $//')"
check "prior EXIT trap: the write still succeeded (rc 0)" "rc=0" "$(grep -x 'rc=0' "$T/s5/marker")"
sig "$T/fn.sh" "$T/s6" dir >/dev/null
check "directory destination: non-zero rc" "rc=2" "$(grep '^rc=' "$T/s6/marker")"
check "directory destination: the message names it" "yes" "$(grep -q 'is a directory' "$T/err" && echo yes || echo no)"
check "directory destination: no temp, nothing moved inside it" "0" "$(find "$T/s6/.evidence" -mindepth 1 ! -name 'shard-0-of-1.tsv' | wc -l | tr -d ' ')"
# mutations, one per fix: the traps removed -> the temp survives a TERM; the -d guard removed -> rc 0 and the file moved inside
grep -vE '^  trap .*(EXIT|INT|TERM)$' "$T/fn.sh" > "$T/fn-mut-sig.sh"
check "mutation (signal fix): the traps removed differ from the original" "yes" "$(cmp -s "$T/fn.sh" "$T/fn-mut-sig.sh" && echo no || echo yes)"
sig "$T/fn-mut-sig.sh" "$T/s7" term >/dev/null
check "mutation: without the cleanup traps a temp is left behind (RED)" "1" "$(temps "$T/s7")"
sed 's/&& \[\[ -d "\$f" \]\]; then/\&\& false; then/' "$T/fn.sh" > "$T/fn-mut-dir.sh"
check "mutation (directory fix): the guard removed differs from the original" "yes" "$(cmp -s "$T/fn.sh" "$T/fn-mut-dir.sh" && echo no || echo yes)"
sig "$T/fn-mut-dir.sh" "$T/s8" dir >/dev/null
check "mutation: without the -d guard rc is 0 (RED)" "rc=0" "$(grep '^rc=' "$T/s8/marker")"

echo "evidence-shard-tmp-selftest: $CASES cases, $FAILED failed"
[ "$FAILED" -eq 0 ]
