#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-selftest.sh -- scripts/artifact-secret-scan.sh must FAIL on a secret planted in a file that an upload
# step publishes, pass on a clean one, ignore a file the upload does not list, and fail closed without gitleaks; and every
# actions/upload-artifact step of .github/workflows/pr.yaml must be preceded by a scan step over the SAME paths and be gated
# on that step's success. EVERY secret-shaped value is built here at run time from /dev/urandom or split string pieces: no
# secret-shaped literal is committed. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL (CI shards install it).
# shellcheck disable=SC2319 # file-wide: two lines here are origin/master's own `[[ $? == 1 ]]; check ... $?` (python3's exit status, intended), kept verbatim; shellcheck flags them only now that check() comes from the shared prelude
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
SCAN="${ARTIFACT_SCAN:-$ROOT/scripts/artifact-secret-scan.sh}"
WF="${PR_WORKFLOW:-$ROOT/.github/workflows/pr.yaml}"
GL="$(bash "$here/../pinned-tool.sh" gitleaks 2>/dev/null || true)"   # the PINNED gitleaks only (a host binary at another version is refused)
if [[ -z "$GL" ]]; then
  if [[ "${REQUIRE_GITLEAKS:-}" == 1 ]]; then echo "FAIL: gitleaks not found and REQUIRE_GITLEAKS=1" >&2; exit 1; fi
  echo "SKIP: gitleaks not installed (REQUIRE_GITLEAKS=1 makes this a failure)"; exit 0
fi
export GITLEAKS="$GL"
# PERF (sharding): the cases are independent scanner runs, so the same script runs ARTSEL_SHARDS (default 4) times in parallel, each process
# with its OWN scratch dir and every fixture, and EXECUTING (tmo) only the cases of its own shard: a case = the scanner runs up to the checks that
# judge them (grp, below). Every shard walks all checks, so each reports the same total n; the parent verifies the totals agree and the owned
# counts sum to n (a case no shard owned, or a shard that diverged, FAILS), replays every shard's FAIL lines in shard order, checks every rc, and
# prints the suite's one summary line. Shard 0's stdout is the serial run's stdout (the others are compared to it).
if [[ -z "${ARTSEL_SHARD_I:-}" && "${ARTSEL_SHARDS:-4}" -gt 1 ]]; then
  K="${ARTSEL_SHARDS:-4}"; SD="$(mktemp -d "${TMPDIR:-/tmp}/artsel.XXXXXX")"; trap 'rm -rf "$SD"' EXIT
  for ((i = 0; i < K; i++)); do
    ( ARTSEL_SHARDS="$K" ARTSEL_SHARD_I="$i" ARTSEL_STATS="$SD/st$i" bash "${BASH_SOURCE[0]}" </dev/null >"$SD/o$i" 2>"$SD/e$i"; echo $? >"$SD/rc$i" ) &
  done
  wait
  bad=0; tn=""; tot_owned=0; tot_fail=0
  for ((i = 0; i < K; i++)); do
    cat "$SD/e$i" >&2
    r="$(cat "$SD/rc$i" 2>/dev/null || echo 99)"
    if [[ "$r" != 0 && "$r" != 1 ]] || ! read -r sn so sf <"$SD/st$i" 2>/dev/null; then
      echo "FAIL: shard $i/$K died (rc=$r) before reporting" >&2; bad=1; continue
    fi
    [[ -z "$tn" ]] && tn="$sn"
    [[ "$sn" == "$tn" ]] || { echo "FAIL: shard $i walked $sn checks, shard 0 walked $tn (the shards diverged)" >&2; bad=1; }
    [[ "$r" == 0 ]] || [[ "$sf" -gt 0 ]] || { echo "FAIL: shard $i exited 1 with no failed check" >&2; bad=1; }
    cmp -s "$SD/o0" "$SD/o$i" || { echo "FAIL: shard $i printed other stdout than shard 0" >&2; bad=1; }
    tot_owned=$((tot_owned + so)); tot_fail=$((tot_fail + sf))
  done
  cat "$SD/o0"
  [[ "$bad" == 0 && "$tot_owned" == "$tn" ]] || { echo "FAIL: the shards own $tot_owned of ${tn:-?} checks" >&2; bad=1; }
  echo "artifact-secret-scan-selftest: ${tn:-0} ok, $tot_fail failed"
  [[ "$bad" == 0 && "$tot_fail" == 0 ]]; exit $?
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }
rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }
run() { bash "$SCAN" "$@" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"; }
rc_is() { [[ "$(cat "$T/rc")" == "$1" ]]; }
rm -rf "$T"   # master's scratch dir: the shared prelude below makes its own (and its own EXIT trap)
# shellcheck source=lib/artifact-secret-scan-base.sh
. "$here/lib/artifact-secret-scan-base.sh"
if [[ -n "${ARTSEL_SHARD_I:-}" ]]; then   # one shard of the parent's driver (above): same fixtures, only its own cases' scanner runs
  SH_K="$ARTSEL_SHARDS"; SH_I="$ARTSEL_SHARD_I"; grp=0; owned=0; MK="$T0/.tmo-seen"
  # a case (grp) = the scanner runs (tmo, in any subshell: the marker file) up to and including the checks that judge them; the checks after a
  # run belong to its case, a check with no run since the last check belongs to the previous case. An unowned run does nothing and its checks do not count.
  tmo() { : > "$MK"; (( grp % SH_K == SH_I )) || return 0; "$PY3" -I "$TMO" "${TMO_S:-420}" "$@"; }
  check() {
    n=$((n+1)); local cur=$(( grp > 0 ? grp - 1 : 0 ))
    if [[ -e "$MK" ]]; then cur=$grp; grp=$((grp+1)); rm -f "$MK"; fi
    (( cur % SH_K == SH_I )) || return 0
    owned=$((owned+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi
  }
fi

# fixture upload dir: what a shard would publish
U="$T/up"; mkdir -p "$U/.evidence"
printf 'suite\tstatus\nfoo-selftest.sh\tok\n' > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 0; check "clean evidence file passes (rc 0)" $?

# 1. a runtime-built GitHub token value in a listed file -> RED, value never printed
tok="gh""p_$(rnd 36)"
printf 'suite\tstatus\nleak\tTOKEN=%s\n' "$tok" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "planted token value in an uploaded file fails the scan (rc 1)" $?
! grep -qF "$tok" "$T/out" "$T/err"; check "the scan never prints the planted value" $?
grep -q 'results.tsv:2 rule=' "$T/err"; check "the finding names file, line and rule" $?

# 2. an env dump (name only, no value shape) -> RED
printf 'GITHUB_%s=x\n' "TOKEN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "env-dump token name fails the scan" $?
printf 'ACTIONS_RUNTIME_%s=x\n' "TOKEN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "ACTIONS_RUNTIME token name fails the scan" $?

# 3. a PEM block header -> RED
printf -- '-----%s RSA PRIVATE KEY-----\n' "BEGIN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "PEM header fails the scan" $?

# 4. exactness: a secret in a file the upload does NOT list is not this step's business; a glob lists it when it matches
printf 'ok\n' > "$U/.evidence/results.tsv"; printf 'T=%s\n' "$tok" > "$U/.evidence/other.log"
run "$U/.evidence/results.tsv"; rc_is 0; check "an unlisted file is not scanned (the scan covers exactly the upload paths)" $?
run "$U/.evidence/*.log"; rc_is 1; check "a glob that lists the file scans it" $?
run "$U/.evidence/*.nothing"; rc_is 0; check "a glob matching nothing scans nothing (the upload's if-no-files-found owns that)" $?

# 5. fail closed without gitleaks
GITLEAKS=/nonexistent PATH=/usr/bin:/bin bash "$SCAN" "$U/.evidence/results.tsv" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"
rc_is 2; check "no gitleaks: exit 2, never a silent pass" $?

# 6. workflow wiring: each upload-artifact step has a scan step right before it over the same paths, gated on its success
cat > "$T/wire.py" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
bad = 0; ups = 0
for jn, job in wf["jobs"].items():
    steps = job.get("steps", [])
    for i, s in enumerate(steps):
        if not str(s.get("uses", "")).startswith("actions/upload-artifact@"):
            continue
        ups += 1
        paths = [p.strip() for p in str(s["with"]["path"]).splitlines() if p.strip()]
        prev = steps[i-1] if i else {}
        sid = prev.get("id")
        run = str(prev.get("run", ""))
        if "scripts/artifact-secret-scan.sh" not in run or not sid:
            print("%s step %d: no scan step with an id right before the upload" % (jn, i)); bad += 1; continue
        if prev.get("if") != "always()":
            print("%s step %d: the scan step must run under always()" % (jn, i)); bad += 1
        miss = [p for p in paths if p not in run]
        if miss:
            print("%s step %d: scan does not list upload path(s) %s" % (jn, i, miss)); bad += 1
        if "steps.%s.outcome == 'success'" % sid not in str(s.get("if", "")):
            print("%s step %d: upload not gated on the scan's success" % (jn, i)); bad += 1
print("uploads=%d bad=%d" % (ups, bad))
sys.exit(1 if bad or ups < 3 else 0)
PY
# vacuous on master (`$(...)` in the name resets `$?`) - honest version below (6b); removal is owner-gated
python3 -I "$T/wire.py" "$WF" > "$T/wire" 2>&1
check "every upload-artifact step is preceded by a scan of its exact paths and gated on it ($(tail -1 "$T/wire"))" $?
# mutations of the workflow copy: the wiring check must go RED on each
sed "s/steps\.[a-z-]*\.outcome == 'success'/true/" "$WF" > "$T/m1.yaml"
python3 -I "$T/wire.py" "$T/m1.yaml" >/dev/null 2>&1; [[ $? == 1 ]]; check "MUTATION upload no longer gated on the scan: wiring check RED" $?
python3 -I "$T/wire.py" "$T/m1.yaml" >/dev/null 2>&1; [[ $? == 1 ]] && echo "MUTATION-RED: upload-ungated"
sed 's#scripts/artifact-secret-scan.sh#scripts/true.sh#' "$WF" > "$T/m2.yaml"
python3 -I "$T/wire.py" "$T/m2.yaml" >/dev/null 2>&1; [[ $? == 1 ]]; check "MUTATION scan step removed from before the uploads: wiring check RED" $?
python3 -I "$T/wire.py" "$T/m2.yaml" >/dev/null 2>&1; [[ $? == 1 ]] && echo "MUTATION-RED: scan-step-removed"

# 6b. HONEST wiring check (p410). The master check above is vacuous (`$(...)` in its name resets `$?`, so it passes whatever wire.py
# says) and its wire.py is looser than the claim in its name; both stay untouched (removal is owner-gated). This one is strict:
# the scan step's `if` is exactly always() optionally && steps.<id>.outcome == 'success' terms (nothing else: no ||, !, false, ?),
# the upload's `if` is the same grammar and names THIS scan's id, and every upload path equals a scan argument (normalised
# directory, exact file name: a longer or shorter name sharing a prefix is a different file).
python3 -I -c "import yaml" 2>/dev/null; check "PyYAML is importable by python3 -I (the wiring mutations exit 1 on a traceback too, so without it they would pass vacuously)" $?
cat > "$T/wire2.py" <<'PY'
import sys, re, shlex, posixpath, yaml
wf = yaml.safe_load(open(sys.argv[1]))
TERM = re.compile(r"^steps\.[A-Za-z0-9_-]+\.outcome == 'success'$")
def terms(cond):
    c = str(cond).strip()
    m = re.fullmatch(r"\$\{\{(.*)\}\}", c, re.S)
    if m:
        c = m.group(1).strip()
    ts = [t.strip() for t in c.split("&&")]
    ok = ts[0] == "always()" and all(TERM.match(t) for t in ts[1:])
    return ts if ok else None
def norm_dir(p):
    p = p.replace("${{ runner.temp }}", "$RUNNER_TEMP").replace("${RUNNER_TEMP}", "$RUNNER_TEMP")
    return posixpath.dirname(p), posixpath.basename(p)
bad = 0; ups = 0
for jn, job in wf["jobs"].items():
    steps = job.get("steps", [])
    for i, s in enumerate(steps):
        if not str(s.get("uses", "")).startswith("actions/upload-artifact@"):
            continue
        ups += 1
        prev = steps[i-1] if i else {}
        sid = prev.get("id"); run = str(prev.get("run", ""))
        if "scripts/artifact-secret-scan.sh" not in run or not sid:
            print("%s step %d: no scan step with an id right before the upload" % (jn, i)); bad += 1; continue
        if terms(prev.get("if", "")) is None:
            print("%s step %d: scan step if must be always() [&& steps.X.outcome == 'success']..." % (jn, i)); bad += 1
        if "continue-on-error" in prev and prev["continue-on-error"] not in (False, "false"):
            print("%s step %d: scan step has continue-on-error set (%r): a finding would not fail the job" % (jn, i, prev["continue-on-error"])); bad += 1
        ut = terms(s.get("if", ""))
        if ut is None or "steps.%s.outcome == 'success'" % sid not in ut:
            print("%s step %d: upload if is not strict or not gated on the scan's success" % (jn, i)); bad += 1
        toks = shlex.split(run.replace("\\\n", " "))
        args = [norm_dir(t) for t in toks[[k for k, t in enumerate(toks) if t.endswith("artifact-secret-scan.sh")][0] + 1:]]
        paths = [p.strip() for p in str(s["with"]["path"]).splitlines() if p.strip()]
        miss = [p for p in paths if norm_dir(p) not in args]
        if miss:
            print("%s step %d: scan does not list upload path(s) %s exactly" % (jn, i, miss)); bad += 1
print("uploads=%d bad=%d" % (ups, bad))
sys.exit(1 if bad or ups < 3 else 0)
PY
python3 -I "$T/wire2.py" "$WF" > "$T/wire2" 2>&1; w2rc=$?; w2sum="$(tail -1 "$T/wire2")"
check "STRICT wiring: every upload-artifact step is preceded by a scan of its exact paths and gated on it ($w2sum)" "$w2rc"
w2red() { python3 -I "$T/wire2.py" "$1" >/dev/null 2>&1; [[ $? == 1 ]]; }
sed 's/^\( *\)if: always()$/\1if: always() \&\& false/' "$WF" > "$T/w2a.yaml"
w2red "$T/w2a.yaml"; check "STRICT MUTATION scan if 'always() && false': wiring RED" $?
sed 's/^\( *\)if: always()$/\1if: always() || steps.x.outcome == '"'"'failure'"'"'/' "$WF" > "$T/w2b.yaml"
w2red "$T/w2b.yaml"; check "STRICT MUTATION scan if 'always() || x': wiring RED" $?
sed 's/^\( *\)if: always()$/\1if: always()x/' "$WF" > "$T/w2c.yaml"
w2red "$T/w2c.yaml"; check "STRICT MUTATION scan if 'always()x': wiring RED" $?
sed "/^ *'\.evidence\/results\.tsv' *\\\\\$/d" "$WF" > "$T/w2d.yaml"
cmp -s "$WF" "$T/w2d.yaml" && check "STRICT MUTATION prefix-only path: the sed changed nothing (fixture drift)" 1
w2red "$T/w2d.yaml"; check "STRICT MUTATION scan lists only .evidence/results.tsv.unstable for an upload of .evidence/results.tsv (prefix, not exact): wiring RED" $?
sed "s/steps\.[a-z-]*\.outcome == 'success'/true/" "$WF" > "$T/w2e.yaml"
w2red "$T/w2e.yaml"; check "STRICT MUTATION upload no longer gated on the scan: wiring RED" $?
sed 's#scripts/artifact-secret-scan.sh#scripts/true.sh#' "$WF" > "$T/w2f.yaml"
w2red "$T/w2f.yaml"; check "STRICT MUTATION scan step removed from before the uploads: wiring RED" $?
perl -pe 's/^( *)if: always\(\)$/$1if: always()\n$1continue-on-error: true/' "$WF" > "$T/w2g.yaml"
cmp -s "$WF" "$T/w2g.yaml" && check "STRICT MUTATION continue-on-error: the perl changed nothing (fixture drift)" 1
w2red "$T/w2g.yaml"; check "STRICT MUTATION scan step continue-on-error: true (a finding would not fail the job): wiring RED" $?
perl -pe 's/^( *)if: always\(\)$/$1if: always()\n$1continue-on-error: \${{ matrix.x }}/' "$WF" > "$T/w2h.yaml"
w2red "$T/w2h.yaml"; check "STRICT MUTATION scan step continue-on-error as an expression: wiring RED" $?
perl -pe 's/^( *)if: always\(\)$/$1if: always()\n$1continue-on-error: false/' "$WF" > "$T/w2i.yaml"
python3 -I "$T/wire2.py" "$T/w2i.yaml" >/dev/null 2>&1; check "STRICT ACCEPT scan step continue-on-error: false is safe: wiring OK" $?
perl -pe 's/^( *)if: always\(\)$/$1if: \${{ always() }}/' "$WF" > "$T/w2j.yaml"
cmp -s "$WF" "$T/w2j.yaml" && check "STRICT ACCEPT if wrapper: the perl changed nothing (fixture drift)" 1
python3 -I "$T/wire2.py" "$T/w2j.yaml" >/dev/null 2>&1; check "STRICT ACCEPT scan if '\${{ always() }}' is the same condition: wiring OK" $?
perl -pe 's/^( *)if: always\(\)$/$1if: >\n$1  always()/' "$WF" > "$T/w2k.yaml"
cmp -s "$WF" "$T/w2k.yaml" && check "STRICT ACCEPT folded if: the perl changed nothing (fixture drift)" 1
python3 -I "$T/wire2.py" "$T/w2k.yaml" >/dev/null 2>&1; check "STRICT ACCEPT scan if as a folded '>' scalar holding only always(): wiring OK" $?

# 7. env-dump-token-name corpus (p359): the bare NAME GITHUB_TOKEN in prose/commit/script text is not a leak; a dump line is.
# Labelled by what a reader sees, not by the rule. The placeholder value is not secret-shaped, so ONLY env-dump-token-name can
# flag a MUST-FLAG case (github-token-value covers real ghs_/ghp_ values, gitleaks the rest). Verdicts are of the whole scan.
C="$T/corpus"; mkdir -p "$C/flag" "$C/pass"
V="placeholder0"
printf 'HOME=/home/runner\nGITHUB_TOKEN=%s\nPATH=/usr/bin\n' "$V" > "$C/flag/env-dump.txt"
printf '{"env": {"GITHUB_TOKEN": "%s", "CI": "true"}}\n' "$V" > "$C/flag/json-key.txt"
printf '"environment": {\\"GITHUB_TOKEN\\": \\"%s\\"}\n' "$V" > "$C/flag/json-escaped.txt"
printf '$ printenv\nSHELL=/bin/bash\nGITHUB_TOKEN=%s\n' "$V" > "$C/flag/printenv.txt"
printf '"Env": [\n  "PATH=/usr/bin",\n  "GITHUB_TOKEN=%s"\n]\n' "$V" > "$C/flag/docker-inspect.txt"
printf '[{"name":"GITHUB_TOKEN","value":"%s"}]\n' "$V" > "$C/flag/k8s-env-pair.txt"
printf 'GITHUB_TOKEN: %s\n' "$V" > "$C/flag/yaml-env.txt"
printf '[{"value":"%s","name":"GITHUB_TOKEN"}]\n' "$V" > "$C/flag/k8s-env-pair-reversed.txt"
printf -- '- name: GITHUB_TOKEN\n  value: %s\n' "$V" > "$C/flag/yaml-pair-name-first.txt"
printf -- '- value: %s\n  name: GITHUB_TOKEN\n' "$V" > "$C/flag/yaml-pair-value-first.txt"
printf '[{"key":"GITHUB_TOKEN","value":"%s"}]\n' "$V" > "$C/flag/key-value-pair.txt"   # no name key: only the ,value shape of the first pattern catches it
printf 'The job gets a read-only GITHUB_TOKEN; it never writes.\n' > "$C/pass/prose.txt"
printf 'curl -H "Authorization: Bearer ${GITHUB_TOKEN}" "$URL"\nexport GH_TOKEN="$GITHUB_TOKEN"\nGITHUB_TOKEN="$X"\n' > "$C/pass/shell-reference.txt"
printf 'env:\n  GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n  GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n' > "$C/pass/workflow-text.txt"
printf '"message": "p337: zizmor online audits use a read-only GITHUB_TOKEN, never a PAT"\n' > "$C/pass/commit-in-provenance.txt"
printf 'p337: zizmor online audits (read-only GITHUB_TOKEN)\n\nCo-Authored-By: A <a@example.com>\n' > "$C/pass/commit-message.txt"
corpus() { # SCAN-script -> prints "<flag caught>/<flag total> <pass clean>/<pass total>"; the files are scanned 6 at a time (independent runs, one result file each)
  local f ft=0 pt=0 R i=0; R="$(mktemp -d "$T/corp.XXXXXX")"; : > "$T/broke"; : > "$R/fc"; : > "$R/pc"
  for f in "$C"/flag/* "$C"/pass/*; do
    i=$((i+1))
    ( tmo bash "$1" "$f" >"$R/$i.o" 2>"$R/$i.e"; r=$?; [[ $r == 2 ]] && echo x >> "$T/broke"
      case "$f" in
        "$C"/flag/*) [[ $r == 1 ]] && grep -q 'rule=env-dump-token-name' "$R/$i.e" && echo x >> "$R/fc" ;;
        *) [[ $r == 0 ]] && echo x >> "$R/pc" ;;
      esac ) &
    (( i % 6 == 0 )) && wait
  done
  wait
  for f in "$C"/flag/*; do ft=$((ft+1)); done; for f in "$C"/pass/*; do pt=$((pt+1)); done
  echo "$(wc -l < "$R/fc" | tr -d ' ')/$ft $(wc -l < "$R/pc" | tr -d ' ')/$pt"; rm -rf "$R"
}
nflag=$(ls "$C/flag" | wc -l | tr -d ' '); npass=$(ls "$C/pass" | wc -l | tr -d ' ')
CV="$(corpus "$SCAN")"; if [[ "$CV" == "$nflag/$nflag $npass/$npass" ]]; then _r=0; else _r=1; fi; check "corpus: every dump shape flags as env-dump-token-name and every bare mention passes ($CV)" "$_r"
# the same corpus on the other names stays strict: a bare ACTIONS_RUNTIME/ID_TOKEN name still flags
printf 'the ACTIONS_ID_TOKEN_REQUEST_%s endpoint\n' "URL" > "$T/bare.txt"
run "$T/bare.txt"; rc_is 1; check "ACTIONS_ID_TOKEN_REQUEST bare name still flags (not narrowed)" $?
# MUTATIONS of the narrowing: each must lose a MUST-FLAG (or a MUST-PASS) and so turn the corpus verdict RED
# a mutation is only a proof if it CHANGES the scanner (cmp), the copy still RUNS (no exit 2: a copy in $T cannot find its config unless
# SECRET_RULES_CONFIG is exported) and the corpus verdict drops: RED for the right reason, not because the mutated scanner is broken
export SECRET_RULES_CONFIG="$ROOT/.gitleaks.toml"
mut() { sed -e "$1" "$SCAN" > "$T/mut.sh"; ! cmp -s "$SCAN" "$T/mut.sh" && [[ "$(corpus "$T/mut.sh")" != "$nflag/$nflag $npass/$npass" && ! -s "$T/broke" ]]; }
mut 's/(\[=:\]/(=/'; check "MUTATION narrowing drops the ':' key shape: corpus RED" $?
mut 's/|,\[\[:space:\]\]\*\${Q}value)/)/'; check "MUTATION narrowing drops the name/value pair shape: corpus RED" $?
mut 's/\[\^\\\$\[:space:\]/[^[:space:]/'; check "MUTATION narrowing no longer excuses a \$ reference: corpus RED" $?
mut 's/^nm=.*/nm="NEVERMATCHES"/'; check "MUTATION narrowing drops the name-key pair shape (either order): corpus RED" $?
mut 's/^gt="GITHUB_TOKEN\${Q}/gt="GITHUB_TOKEN_NEVER${Q}/'; check "MUTATION narrowing misses every dump: corpus RED" $?
mut 's/^gt="GITHUB_TOKEN.*/gt="GITHUB_TOKEN"/'; check "MUTATION name-only rule restored: corpus RED (bare mentions flag)" $?

# 8. determinism (p347): the image-scan archive must not carry the push event. max-mode provenance embeds every commit message of
# the push (github_event_payload), so a message that mentions a token name flipped the verdict with the image unchanged.
# (a) the scanner stays strict on such an archive; (b) the same archive without the payload is clean; (c) the build step that
# produces a scanned/uploaded OCI archive must set `provenance: false`.
provenance_cases() {
O="$T/oci"; mkdir -p "$O"
printf '{"environment":{"github_event_payload":{"commits":[{"message":"debug dump: %s=placeholder0"}]}}}\n' "GITHUB_""TOKEN" > "$O/prov.json"
run "$O/prov.json"; rc_is 1; check "an archive whose provenance embeds a commit message naming a token fails the scan when it holds a dump line (strict, content-only; a bare mention is p359's pass)" $?
printf '{"environment":{"github_event_payload":{"commits":[{"message":"zizmor online"}]}}}\n' > "$O/prov.json"
run "$O/prov.json"; rc_is 0; check "the same archive without the token name passes (verdict depends on content only)" $?
cat > "$T/prov.py" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
bad = 0; n = 0
for jn, job in wf["jobs"].items():
    for i, s in enumerate(job.get("steps", [])):
        w = s.get("with") or {}
        if str(s.get("uses", "")).startswith("docker/build-push-action@") and "type=oci" in str(w.get("outputs", "")):
            n += 1
            if w.get("provenance") is not False:
                print("%s step %d: OCI archive build without provenance: false" % (jn, i)); bad += 1
print("oci-builds=%d bad=%d" % (n, bad))
sys.exit(1 if bad or n < 1 else 0)
PY
python3 -I "$T/prov.py" "$WF" > "$T/prov" 2>&1; rcp=$?
pv="$(tail -1 "$T/prov")"
check "every build-push-action that exports a scanned OCI archive sets provenance: false ($pv)" "$rcp"
grep -v '^ *provenance: false$' "$WF" > "$T/m3.yaml"
python3 -I "$T/prov.py" "$T/m3.yaml" >/dev/null 2>&1; rc3=$?
[[ $rc3 == 1 ]]; check "MUTATION provenance: false removed: the archive check is RED" $?
}
provenance_cases

# 9. recall (p374, notes/cycles/2026-12-17-scan-recall.md): archives, DB URLs, split values, base64 values, a bare AWS secret and a generic
# password. Every credential is built here at run time (urandom / python secrets); nothing secret-shaped is committed. Each blind spot has a
# must-flag case, a must-pass lookalike, and a MUTATION that disables the fix (a copy of the scanner, or of the rules, with it switched off).
# shellcheck source=lib/artifact-secret-scan-recall.sh
. "$here/lib/artifact-secret-scan-recall.sh"
A="$T/ar"; mkdir -p "$A/src"
# the CI image has no `zip` binary: build archives with python's zipfile (mkzip OUT FILE...; MKZIP_ENC=1 sets the encrypted flag bit on every entry)
mkzip() { "$PY3" -I -c '
import sys, os, zipfile
out, files, enc = sys.argv[1], sys.argv[2:], os.environ.get("MKZIP_ENC") == "1"
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for f in files:
        zi = zipfile.ZipInfo(os.path.basename(f))
        zi.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(zi, open(f, "rb").read())
        if enc: z.filelist[-1].flag_bits |= 0x1   # writestr resets the bit; the central directory (written on close) is what the scanner reads
' "$@"; }
printf 'region=x\nKEY=%s\n' "$AK" > "$A/src/leak.env"; printf 'nothing to see\n' > "$A/src/ok.txt"
( cd "$A/src" && tar -cf ../leak.tar leak.env && tar -czf ../leak.tgz leak.env && mkzip ../leak.zip leak.env && tar -czf ../clean.tgz ok.txt && mkzip ../clean.zip ok.txt )
for x in leak.tar leak.tgz leak.zip; do
  run "$A/$x"; rc_is 1 && err_has 'rule=aws-access-token' && err_has 'entry=leak.env'; check "archive $x: the secret inside it is found and named by entry" $?
done
( cd "$A" && mkzip nest.zip leak.tgz )
run "$A/nest.zip"; rc_is 1; check "a tgz inside a zip is unpacked too (nesting)" $?
run "$A/clean.tgz" "$A/clean.zip"; rc_is 0; check "clean tgz and zip pass" $?
mut unpack 's/^DO_UNPACK = True/DO_UNPACK = False/'; check "mutation unpack is a real change" $?
mut unpackns 's/^DO_UNPACK = True/DO_UNPACK = False/;s/^DO_STRINGS = True .*/DO_STRINGS = False/;s/^DO_LEAD = True .*/DO_LEAD = False/'; check "mutation unpackns is a real change" $?   # the top-level archive itself is also scanned as strings now, so unpacking is proved with that off
mrun unpackns "$A/leak.zip"; rc_is 0; check "MUTATION unpacking disabled: the zip secret goes undetected" $?
mrun unpackns "$A/leak.tgz"; rc_is 0; check "MUTATION unpacking disabled: the tgz secret goes undetected" $?
python3 -I - "$A" <<'PY'
import sys, zipfile, tarfile, io
a = sys.argv[1]
for nm, name in (("slip", "../../evil.env"), ("abs", "/etc/evil.env")):
    with zipfile.ZipFile("%s/%s.zip" % (a, nm), "w") as z:
        z.writestr(name, "x=1\n")
    with tarfile.open("%s/%s.tar" % (a, nm), "w") as t:
        i = tarfile.TarInfo(name); i.size = 4; t.addfile(i, io.BytesIO(b"x=1\n"))
with zipfile.ZipFile("%s/many.zip" % a, "w") as z:
    for k in range(6): z.writestr("f%d" % k, "x")
with tarfile.open("%s/big.tar" % a, "w") as t:
    i = tarfile.TarInfo("big"); i.size = 5000; t.addfile(i, io.BytesIO(b"a" * 5000))
PY
for x in slip.zip abs.zip slip.tar abs.tar; do run "$A/$x"; rc_is 2 && err_has 'unsafe entry path'; check "zip-slip / absolute-path archive $x is refused (exit 2, reason)" $?; done
mut slip 's/^    return n.startswith.*/    return False/'; check "mutation slip is a real change" $?
mrun slip "$A/slip.zip"; rc_is 0; check "MUTATION path check removed: the zip-slip archive is no longer refused" $?
mrun slip "$A/abs.tar"; rc_is 0; check "MUTATION path check removed: the absolute-path tar is no longer refused" $?
MKZIP_ENC=1 mkzip "$A/enc.zip" "$A/src/leak.env"
run "$A/enc.zip"; rc_is 2 && err_has 'encrypted'; check "an encrypted zip fails closed (exit 2, reason)" $?
mut enc 's/^                if i.flag_bits & 0x1:/                if False:/'; check "mutation enc is a real change" $?
mrun enc "$A/enc.zip"; ! err_has 'encrypted zip entry'; check "MUTATION encrypted check removed: the encrypted reason is gone" $?
head -c 40 "$A/leak.zip" > "$A/trunc.zip"; head -c 40 "$A/leak.tgz" > "$A/trunc.tgz"
for x in trunc.zip trunc.tgz; do run "$A/$x"; rc_is 2 && err_has 'corrupt'; check "corrupt archive $x fails closed (exit 2, reason)" $?; done
ARTIFACT_SCAN_MAX_ENTRIES=3 run "$A/many.zip"; rc_is 2 && err_has 'entry count over the cap'; check "an archive over the entry cap fails closed" $?
ARTIFACT_SCAN_MAX_BYTES=1000 run "$A/big.tar"; rc_is 2 && err_has 'over the cap'; check "an archive over the size cap fails closed" $?
ARTIFACT_SCAN_MAX_DEPTH=1 run "$A/nest.zip"; rc_is 2 && err_has 'nesting'; check "an archive nested over the depth cap fails closed" $?
mut cap 's/^    if st\["e"\] > MAXE:/    if False:/;s/if len(infos) + st\["e"\] > MAXE:/if False:/'; check "mutation cap is a real change" $?
ARTIFACT_SCAN_MAX_ENTRIES=3 mrun cap "$A/many.zip"; ! err_has 'entry count over the cap'; check "MUTATION entry cap removed: the entry-count refusal is gone" $?
# every decompression layer counts toward the depth cap (a gz re-entered at the same depth: 6 nested gz scanned, 3000 hit RecursionError)
python3 -I - "$A" <<'NGZ'
import sys, gzip
a = sys.argv[1]
for n in (4, 5):
    b = b"nothing to see\n"
    for _ in range(n):
        b = gzip.compress(b, mtime=0)
    open("%s/gz%d.gz" % (a, n), "wb").write(b)
NGZ
run "$A/gz4.gz"; rc_is 0; check "4 nested gz (the default depth cap) are scanned (rc 0)" $?
run "$A/gz5.gz"; rc_is 2 && err_has 'nesting'; check "MAXD+1 (5) nested gz fail closed (rc 2, nesting)" $?
mut gzd 's/^        d2 = depth if sniff.*/        d2 = depth/'; check "mutation gzd is a real change" $?
mrun gzd "$A/gz5.gz"; rc_is 0; check "MUTATION a gz layer not counted toward the depth cap: 5 nested gz are scanned (rc 0)" $?
# a JVM image chain: OCI tar(1) > gz layer + tar (2 levels together, tar.gz = 1) > fat jar(3) > nested jar(4): must fit the default cap and be scanned
python3 -I - "$A" "$AK" <<'OCI'
import sys, io, gzip, tarfile, zipfile, hashlib, json
a, key = sys.argv[1], sys.argv[2]
def build(name, res):
    inner = io.BytesIO()
    with zipfile.ZipFile(inner, "w") as z: z.writestr("app/config.properties", res)
    fat = io.BytesIO()
    with zipfile.ZipFile(fat, "w") as z:
        z.writestr("META-INF/MANIFEST.MF", "Manifest-Version: 1.0\n"); z.writestr("BOOT-INF/lib/dep.jar", inner.getvalue())
    layer = io.BytesIO()
    with tarfile.open(fileobj=layer, mode="w") as t:
        ti = tarfile.TarInfo("app/app.jar"); ti.size = len(fat.getvalue()); t.addfile(ti, io.BytesIO(fat.getvalue()))
    gzl = gzip.compress(layer.getvalue(), mtime=0)
    h = hashlib.sha256(gzl).hexdigest()
    idx = json.dumps({"schemaVersion": 2, "manifests": []}).encode()
    with tarfile.open("%s/%s.tar" % (a, name), "w") as t:
        for n, d in (("index.json", idx), ("oci-layout", b'{"imageLayoutVersion":"1.0.0"}'), ("blobs/sha256/" + h, gzl)):
            ti = tarfile.TarInfo(n); ti.size = len(d); t.addfile(ti, io.BytesIO(d))
build("oci-key", "aws_key=%s\n" % key)
build("oci-clean", "nothing to see here\n")
b = b"nothing to see\n"
for _ in range(2): b = gzip.compress(b, mtime=0)
open("%s/gz2.gz" % a, "wb").write(b)
OCI
run "$A/oci-key.tar"; rc_is 1 && err_has "rule=aws-access-token"; check "OCI tar > gz layer > tar > fat jar > nested jar with a key in the innermost resource: found (rc 1)" $?
run "$A/oci-clean.tar"; rc_is 0; check "the same OCI chain without a key is scanned and clean (rc 0)" $?
mut tgz2 's/^        d2 = depth if sniff.*/        d2 = depth + 1/'; check "mutation tgz2 is a real change" $?
mrun tgz2 "$A/oci-key.tar"; rc_is 2 && err_has 'nesting'; check "MUTATION tar.gz counted as 2 levels: the OCI chain exits 2 (nesting)" $?
ARTIFACT_SCAN_MAX_DEPTH=1 run "$A/gz2.gz"; rc_is 2 && err_has 'nesting'; check "gz-in-gz over the limit (MAXD 1) still fails closed (rc 2): compression in compression counts each layer" $?
# ARTIFACT_SCAN_MAX_ENTRIES bounds archive entries only (documented in the script header): a plain file in a scanned directory is bounded by its bytes
mkdir -p "$A/many-plain"; for i in $(seq 1 300); do printf 'x%s\n' "$i" > "$A/many-plain/f$i.txt"; done
ARTIFACT_SCAN_MAX_ENTRIES=50 run "$A/many-plain"; rc_is 0; check "pinning (documented contract): 300 plain files in a directory with MAX_ENTRIES=50 pass: the cap is for archive entries only" $?

# 2. DB URL with a password
D="$T/db"; mkdir -p "$D"
pw="$(rnd 20)"
printf 'DATABASE_URL=postgres://app:%s@db.prod.internal:5432/app\n' "$pw" > "$D/pg.env"
printf 'cache = "redis://default:%s@cache.prod.internal:6379"\n' "$pw" > "$D/redis.txt"
printf '{"uri": "mongodb+srv://svc:%s@cluster0.prod.example.net/x"}\n' "$pw" > "$D/mongo.json"
printf 'mysql://root:%s@10.0.3.4/app\n' "$pw" > "$D/mysql.log"
for x in pg.env redis.txt mongo.json mysql.log; do run "$D/$x"; rc_is 1 && err_has 'rule=prod-db-url-password'; check "DB URL with a password ($x) is flagged by prod-db-url-password" $?; done
{ printf 'postgres://user:password@db.example.org/app\npostgres://app:changeme@db.example.org/app\n'
  printf 'postgres://app:${DB_PASS}@db.example.org/app\npostgres://app:$DB_PASS@db.example.org/app\npostgres://app:<password>@db.example.org/app\n'
  printf 'redis://127.0.0.1:6379\npostgres://app@db.example.org/app\nhttps://example.org:8443/path\n'
  printf 'postgres://app:{{ .Values.pw }}@db.example.org/app\npostgres://app:%%s@db.example.org/app\n'; } > "$D/ok.txt"
run "$D/ok.txt"; rc_is 0; okrc=$?; okerr="$(head -c 150 "$T/err" | tr '\n' ' ')"; check "placeholders, references and URLs without a password pass ($okerr)" "$okrc"
drop_rule prod-db-url-password "$T/no-db.toml"; check "mutation helper drops the db-url rule" $?
SECRET_RULES_CONFIG="$T/no-db.toml" run "$D/pg.env"; rc_is 0; check "MUTATION db-url rule removed: the connection string goes undetected" $?

# 3. split values: a backslash continuation and adjacent / concatenated quoted strings are joined into a shadow copy
Sp="$T/sp"; mkdir -p "$Sp"
h1="${AK:0:9}"; h2="${AK:9}"
printf 'export K="%s\\\n   %s"\n' "$h1" "$h2" > "$Sp/cont.sh"   # shell: backslash-newline joins; leading blanks are the next line's
printf 'export K="%s\\\n%s"\n' "$h1" "$h2" > "$Sp/cont2.sh"
printf 'key = "%s" + "%s"\n' "$h1" "$h2" > "$Sp/plus.py"
printf 'key = "%s" "%s"\n' "$h1" "$h2" > "$Sp/adj.c"
printf 'key = (\n    "%s"\n    "%s"\n)\n' "$h1" "$h2" > "$Sp/paren.py"
printf "key = '%s' . '%s';\n" "$h1" "$h2" > "$Sp/dot.php"
for x in cont2.sh plus.py adj.c paren.py dot.php; do run "$Sp/$x"; rc_is 1 && err_has 'shadow=norm'; check "a secret split across a continuation / concatenation ($x) is found in the normalised shadow" $?; done
mut norm 's/^DO_NORM = True/DO_NORM = False/'; check "mutation norm is a real change" $?
for x in cont2.sh plus.py adj.c paren.py dot.php; do mrun norm "$Sp/$x"; rc_is 0; check "MUTATION normalise pass disabled: $x goes undetected" $?; done
printf 'msg = "hello" + "world"\nA="x" \\\n  "y"\n' > "$Sp/ok.py"; run "$Sp/ok.py"; rc_is 0; check "ordinary concatenation and continuations pass" $?

# 4. base64: a run of 40+ characters is decoded in place into a shadow copy (JSON, k8s data:, bare, twice-encoded)
B="$T/b64"; mkdir -p "$B"
b64s() { printf '%s' "$1" | base64 | tr -d '\n'; }
GH="ghp_$(rnd 36)"
printf '{"blob":"%s","n":1}\n' "$(b64s "aws_access_key_id = $AK")" > "$B/json.json"
printf 'data:\n  payload: %s\n' "$(b64s "TOKEN=$GH")" > "$B/k8s.yaml"
printf '%s\n' "$(b64s "export GH_TOKEN=$GH")" > "$B/bare.txt"
printf '{"x":"%s"}\n' "$(b64s "$(b64s "token $GH")")" > "$B/twice.json"
for x in json.json k8s.yaml bare.txt twice.json; do run "$B/$x"; rc_is 1 && err_has 'shadow=b64'; check "a base64-wrapped secret ($x) is found in the decoded shadow" $?; done
mut b64 's/^DO_B64 = True/DO_B64 = False/'; check "mutation b64 is a real change" $?
for x in json.json k8s.yaml bare.txt twice.json; do mrun b64 "$B/$x"; rc_is 0; check "MUTATION base64 decode disabled: $x goes undetected" $?; done
head -c 120 /dev/urandom | base64 > "$B/noise.b64"; printf '{"sha":"%s"}\n' "$(rndset '0-9a-f' 64)" > "$B/sha.json"
run "$B/noise.b64" "$B/sha.json"; rc_is 0; check "random binary base64 and a sha256 hex digest pass" $?

# 5. a bare AWS secret and a generic password (entropy gated)
W="$T/pw"; mkdir -p "$W"
AS="$(rndset 'A-Za-z0-9' 17)/$(rndset 'A-Za-z0-9' 17)+$(rndset 'A-Za-z0-9' 4)"  # a '/' and a '+': outside gitleaks' generic-api-key value class
printf 'aws_secret_access_key = %s\n' "$AS" > "$W/aws.ini"
printf '{"AWS_SECRET_ACCESS_KEY": "%s"}\n' "$AS" > "$W/aws.json"
printf 'AWS_SECRET_ACCESS_KEY=%s\n' "$AS" > "$W/aws.env"
for x in aws.ini aws.json aws.env; do run "$W/$x"; rc_is 1 && err_has 'rule=prod-aws-secret-near-keyword'; check "a bare AWS secret ($x) is flagged by prod-aws-secret-near-keyword" $?; done
PW="$(rnd 4)!#$(rnd 10)"   # `!#` ends the generic-api-key value early, so only the password rule reads it whole
printf 'DB_PASSWORD=%s\n' "$PW" > "$W/p.env"; printf '{"password": "%s"}\n' "$PW" > "$W/p.json"; printf 'passwd: %s\n' "$PW" > "$W/p.yaml"; printf 'mysql --pwd=%s\n' "$PW" > "$W/p.sh"
for x in p.env p.json p.yaml p.sh; do run "$W/$x"; rc_is 1 && err_has 'rule=prod-password-assignment'; check "a generic password assignment ($x) is flagged by prod-password-assignment" $?; done
# (a) a credential-shaped assignment is a credential: `aws_secret_access_key = <40 chars>` is flagged, whatever the 40 chars look like
hexhi() { local v; while :; do v="$(rndset '0-9a-f' 40)"; [[ "$(printf '%s' "$v" | fold -w1 | sort -u | wc -l)" -ge 15 ]] && { printf '%s' "$v"; return; }; done; }   # 15+ of the 16 hex digits: clears the generic rule's entropy gate on every run (a plain random 40-hex sometimes does not)
H40="$(hexhi)"; A40="$(rndset 'A-Za-z0-9' 40)"
printf 'aws_secret_access_key = %s\n' "$H40" > "$W/a-hex.txt"; printf 'aws_secret_access_key = %s\n' "$A40" > "$W/a-alnum.txt"
for x in a-hex.txt a-alnum.txt; do run "$W/$x"; rc_is 1; check "an aws_secret_access_key assignment of 40 characters ($x) is flagged" $?; done
# "default rules off" also drops the p689 same-id stub of generic-api-key (it is only an allowlist on the default: with the default off gitleaks refuses to load a rule with no regex and no path, which is a config error, not "undetected")
awk '/^\[\[rules\]\]$/ { getline nx; if (nx ~ /^id = "generic-api-key"$/) { skip = 1; next } print; print nx; next } skip { if ($0 ~ /^regexes = /) skip = 0; next } { print }' "$ROOT/.gitleaks.toml" | sed 's/^useDefault = true$/useDefault = false/' > "$T/no-generic.toml"; ! cmp -s "$ROOT/.gitleaks.toml" "$T/no-generic.toml"; check "mutation helper turns gitleaks' default rules (generic-api-key) off" $?
SECRET_RULES_CONFIG="$T/no-generic.toml" run "$W/a-hex.txt"; rc_is 0; check "MUTATION default rules (generic-api-key) off: the 40-hex assignment goes undetected (case (a) can fail)" $?
# (b) the word aws near a 40-hex git sha, with no key assignment, is not a credential; the same sha behind a key assignment is (a)
{ printf 'deployed to aws at commit %s\n' "$H40"; printf 'aws-lambda image sha %s\n' "$(rndset '0-9a-f' 40)"; printf 'git checkout %s  # aws region us-east-1\n' "$(rndset '0-9a-f' 40)"; } > "$W/b-sha.txt"
run "$W/b-sha.txt"; rc_is 0; check "the word aws near a 40-hex git sha, with no key assignment, passes" $?
sed 's/^deployed to aws at commit /aws_secret_access_key = /' "$W/b-sha.txt" > "$W/b-mut.txt"; ! cmp -s "$W/b-sha.txt" "$W/b-mut.txt"; check "mutation (b) is a real change" $?
run "$W/b-mut.txt"; rc_is 1; check "MUTATION key assignment added to the sha line: flagged (case (b) can fail)" $?
# (c) placeholders and references to a secret are not secrets; (d) code that READS a password is not one either
printf 'aws_secret_access_key = <your-secret-access-key-here>\naws_secret_access_key = ${AWS_SECRET_ACCESS_KEY}\naws_secret_access_key = %s\npassword = changeme\npassword: ${DB_PASSWORD}\nDB_PASSWORD=<password>\npassword=xxxxxxxx\n' "$(printf 'x%.0s' $(seq 40))" > "$W/c-ph.txt"
run "$W/c-ph.txt"; rc_is 0; check "placeholders and references (<your-key>, \${VAR}, xxxx, changeme) pass" $?
printf 'password = os.environ["PASSWORD"]\nDB_PASSWORD = os.environ["DB_PASSWORD"]\npassword = getpass.getpass()\nconfig.password = args.password\npassword = "password123"\nthe aws region %s\n' "$AS" > "$W/d-code.txt"
run "$W/d-code.txt"; rc_is 0; check "code that reads a password (os.environ, getpass, args.password) passes" $?
# the passing files must be passing for the right reason: swap each placeholder/reader for a real literal and the scan goes RED
KW=pass; KW="${KW}word"   # the keyword is built, so no literal `password = <value>` sits in this source
sed -e 's/<your-secret-access-key-here>/'"$H40"'/' -e 's/^password = changeme$/'"$KW = $PW"'/' -e 's/^password=xxxxxxxx$/'"$KW=$PW"'/' "$W/c-ph.txt" > "$W/c-mut.txt"; ! cmp -s "$W/c-ph.txt" "$W/c-mut.txt"; check "mutation (c) is a real change" $?
run "$W/c-mut.txt"; rc_is 1; check "MUTATION placeholders replaced by real values: flagged (case (c) can fail)" $?
sed -e 's/getpass\.getpass()$/'"$PW"'/' -e 's/args\.password$/'"$PW"'/' "$W/d-code.txt" > "$W/d-mut.txt"; ! cmp -s "$W/d-code.txt" "$W/d-mut.txt"; check "mutation (d) is a real change" $?
run "$W/d-mut.txt"; rc_is 1; check "MUTATION readers replaced by real values: flagged (case (d) can fail)" $?
python3 -I - "$ROOT/.gitleaks.toml" "$T/no-allow.toml" <<'PY'
import sys, re
out, skip = [], False
for l in open(sys.argv[1]).read().split("\n"):
    if l.startswith("[[rules.allowlists]]"): skip = True; continue
    if skip and l.startswith("["): skip = False
    if not skip: out.append(l)
open(sys.argv[2], "w").write("\n".join(out))
PY
check "mutation helper empties every rule allowlist" $?
SECRET_RULES_CONFIG="$T/no-allow.toml" run "$W/d-code.txt"; rc_is 1; check "MUTATION every rule allowlist emptied: the code that reads a password is flagged (case (d) can fail)" $?
drop_rule prod-aws-secret-near-keyword "$T/no-aws.toml"; drop_rule prod-password-assignment "$T/no-pw.toml"; check "mutation helpers drop the aws and password rules" $?
# not rc 0: a newer gitleaks (8.30) reads the "/" and "+" in its own generic-api-key, so the secret is still caught; what the mutant must lose is THIS rule
SECRET_RULES_CONFIG="$T/no-aws.toml" run "$W/aws.ini"; ! err_has 'rule=prod-aws-secret-near-keyword'; check "MUTATION aws-secret rule removed: prod-aws-secret-near-keyword no longer flags the bare AWS secret" $?
SECRET_RULES_CONFIG="$T/no-pw.toml" run "$W/p.env"; rc_is 0; check "MUTATION password rule removed: the generic password goes undetected" $?

# 6. recall corpus: 16 credential classes x 12 carriers, regenerated every run. CORPUS_PRINT=1 prints the counts; the verdict below needs
# every carrier of every class this change targets, and the blind-spot carriers of the rest, to be caught.
gen_corpus() { python3 -I - "$1" <<'PY'
import sys, os, secrets, string, json, base64, io, tarfile, zipfile
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
AN = string.ascii_letters + string.digits
def r(n, al=AN): return "".join(secrets.choice(al) for _ in range(n))
pem = "-----BEGIN " + "PRIVATE KEY-----\n" + "\n".join(r(64, AN + "+/") for _ in range(6)) + "\n-----END " + "PRIVATE KEY-----"
classes = [
 ("aws-akid", "AWS_ACCESS_KEY_ID", "AKIA" + r(16, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")),
 ("aws-secret", "AWS_SECRET_ACCESS_KEY", r(40, AN + "/+")),
 ("github-pat", "GH_TOKEN", "ghp_" + r(36)),
 ("github-fine", "GH_TOKEN", "github_pat_" + r(22) + "_" + r(59)),
 ("slack-bot", "SLACK_TOKEN", "xoxb-" + r(11, string.digits) + "-" + r(12, string.digits) + "-" + r(24)),
 ("stripe", "STRIPE_KEY", "sk_live_" + r(24)),
 ("gcp-api", "GOOGLE_API_KEY", "AIza" + r(35, AN + "_-")),
 ("pem", "TLS_KEY", pem),
 ("jwt", "AUTH", "eyJ" + r(20) + ".eyJ" + r(30) + "." + r(43)),
 ("db-url", "DATABASE_URL", "postgres://app:" + r(20) + "@db.prod.internal:5432/app"),
 ("password", "DB_PASSWORD", r(9) + "!#" + r(14)),
 ("evm-key", "SIGNER_PRIVATE_KEY", "0x" + r(64, "0123456789abcdef")),
 ("npm", "NPM_TOKEN", "npm_" + r(36)),
 ("sendgrid", "SENDGRID_KEY", "SG." + r(22) + "." + r(43)),
 ("twilio", "TWILIO_KEY", "SK" + r(32, "0123456789abcdef")),
 ("url-query", "URL", "https://api.prod.example.net/v1/items?api_key=" + r(32)),
]
def lines(name, v): return "%s=%s\n" % (name, v) if "\n" not in v else "%s=\"%s\"\n" % (name, v)
for cls, name, v in classes:
    L = lines(name, v)
    k = max(1, min(len(v) // 2, 12)) if "\n" not in v else 30
    p = lambda c: os.path.join(out, "%s.%s" % (cls, c))
    def w(c, s, mode="w"):
        with open(p(c), mode) as f: f.write(s)
    w("plain", L)
    w("env", "HOME=/home/app\nexport " + L + "TZ=UTC\n")
    w("json", json.dumps({name: v}) + "\n")
    w("yaml", "service:\n  env:\n    %s: %s\n" % (name, json.dumps(v)))
    w("shell", "%s=%s ./run.sh\n" % (name, json.dumps(v) if "\n" in v else v))
    ent = (cls + ".env", L.encode())
    with tarfile.open(p("tar"), "w") as t:
        i = tarfile.TarInfo(ent[0]); i.size = len(ent[1]); t.addfile(i, io.BytesIO(ent[1]))
    with tarfile.open(p("tgz"), "w:gz") as t:
        i = tarfile.TarInfo(ent[0]); i.size = len(ent[1]); t.addfile(i, io.BytesIO(ent[1]))
    with zipfile.ZipFile(p("zip"), "w") as z: z.writestr(ent[0], ent[1])
    w("b64json", json.dumps({"payload": base64.b64encode(L.encode()).decode()}) + "\n")
    if "\n" in v:
        a, b = v.split("\n", 1); w("split", "%s=\"%s\\\n%s\"\n" % (name, a, b))
        w("concat", "x = (\n  \"%s\\n\"\n  \"%s\"\n)\n" % (a, b.replace("\n", "\\n")))
    else:
        w("split", "%s=\"%s\\\n%s\"\n" % (name, v[:k], v[k:]))
        w("concat", "%s = \"%s\" + \"%s\"\n" % (name, v[:k], v[k:]))
    w("log", "2026-12-17T10:00:00Z INFO connecting using %s retries=3\n" % L.strip().replace("\n", " "))
PY
}
recall() { # SCRIPT CONFIG DIR -> "caught total": the files the scanner names in a FINDING line, over the files in DIR
  local files=("$3"/*)
  GITLEAKS="$GL" SECRET_RULES_CONFIG="$2" tmo bash "$1" "${files[@]}" >"$T/o" 2>"$T/e"
  python3 -I - "$T/e" "$3" <<'PY'
import sys, re
seen = set()
for l in open(sys.argv[1]):
    m = re.match(r"FINDING: (.*?):\d+ rule=", l)
    if m: seen.add(m.group(1))
import os
miss = sorted(set(os.listdir(sys.argv[2])) - set(os.path.basename(x) for x in seen))
if os.environ.get("CORPUS_PRINT"): print("missed: " + " ".join(miss), file=sys.stderr)
print(len(seen), len(os.listdir(sys.argv[2])))
PY
}
CORP="$T/corpus-recall"; gen_corpus "$CORP"
rc="$(recall "$SCAN" "$ROOT/.gitleaks.toml" "$CORP")"
[[ -z "${CORPUS_PRINT:-}" ]] || echo "corpus recall (caught total): $rc" >&2
if [[ -n "${CORPUS_PRINT:-}" && -n "${RECALL_BASELINE_DIR:-}" ]]; then   # the same corpus against an older scanner + rules (counts only)
  echo "corpus recall BEFORE (baseline $RECALL_BASELINE_DIR): $(recall "$RECALL_BASELINE_DIR/scripts/artifact-secret-scan.sh" "$RECALL_BASELINE_DIR/.gitleaks.toml" "$CORP")" >&2
fi
if [[ "${rc%% *}" == "${rc##* }" ]]; then _r=0; else _r=1; fi; check "the regenerated corpus (16 classes x 12 carriers) is caught in full ($rc)" "$_r"

# 7. names (p374 follow-up): gitleaks' DEFAULT path allowlist (images, go.sum, lockfiles, vendored dirs) must never apply to an artifact. The top-level
# file is copied under a neutral name; the report keeps the original name.
PA="$T/pa"; mkdir -p "$PA"
for nm in go.sum package-lock.json yarn.lock Cargo.lock shot.jpg logo.png pic.svg gitleaks.toml; do printf 'KEY=%s\n' "$AK" > "$PA/$nm"; done
for nm in go.sum package-lock.json shot.jpg logo.png gitleaks.toml; do
  run "$PA/$nm"; rc_is 1 && err_has "FINDING: $PA/$nm:1 rule=aws-access-token"; check "a secret in a file named like an allowlisted path ($nm) is found and reported under that name" $?
done
run "$PA"/*; rc_is 1; check "every allowlisted-looking name flagged in one call" $?
# The mutation changes ONLY the staged name (the original basename is kept). A key in go.sum is still reached by the strings shadow (a neutral .txt name), so the
# case that proves the names fix ALONE has no shadow at all: the file is over ARTIFACT_SCAN_SHADOW_MAX (accepted with ARTIFACT_SCAN_ALLOW_PARTIAL=1) and only the staged copy is scanned.
mut names 's/^        nm = .*# mut:names$/        nm = os.path.basename(f)/'; check "mutation names is a real change (the staged name only: the shadows stay on)" $?
{ for i in 1 2 3 4 5 6 7 8; do printf 'padding padding padding padding padding padding padding\n'; done; printf 'KEY=%s\n' "$AK"; } > "$PA/pad.go.sum"; cp "$PA/pad.go.sum" "$PA/pad.jpg"
for nm in pad.go.sum pad.jpg; do
  ARTIFACT_SCAN_SHADOW_MAX=100 ARTIFACT_SCAN_ALLOW_PARTIAL=1 run "$PA/$nm"; rc_is 1 && err_has "FINDING: $PA/$nm:9 rule=aws-access-token"; check "no shadow ($nm over the shadow cap, accepted): the staged neutral name alone finds the key (rc 1)" $?
  ARTIFACT_SCAN_SHADOW_MAX=100 ARTIFACT_SCAN_ALLOW_PARTIAL=1 mrun names "$PA/$nm"; rc_is 0; check "MUTATION original name kept: the key in $nm goes undetected without a shadow (rc 0; proves the names fix alone)" $?
done
mrun names "$PA/go.sum"; rc_is 1; check "with the shadows on, the same mutation is still caught through the strings shadow (so the no-shadow case above is the names proof)" $?
# 7b. fail closed on staging (p374 review, finding 6): a listed file the scan cannot read must be REPORTED and exit 2, never silently skipped
# (before: `except OSError: pass` left it out of the scan and the run passed). A readable decoy beside it must not mask the refusal.
# A privileged user can read mode 000, so the case needs a non-root user.
if [[ "$(id -u)" != 0 ]]; then
  FC="$T/fc"; mkdir -p "$FC"; printf 'KEY=%s\n' "$AK" > "$FC/unreadable.env"; printf 'ok\n' > "$FC/fine.txt"; chmod 000 "$FC/unreadable.env"
  run "$FC/fine.txt" "$FC/unreadable.env"; rc_is 2 && err_has "cannot read $FC/unreadable.env"; check "an unreadable listed file is reported by name and exits 2 (fail closed)" $?
  mut failclosed 's/if bad or staged != len(names):   # mut:failclosed/if False:/'; check "mutation failclosed is a real change" $?
  mrun failclosed "$FC/fine.txt" "$FC/unreadable.env"; rc_is 0; check "MUTATION staging check removed: the unreadable file is silently skipped (rc 0)" $?
  chmod 600 "$FC/unreadable.env"
fi

# 8 onward (precision, 8a-8j): artifact-secret-scan-precision-selftest.sh; 9 onward (fail-closed inputs, archives, p410 recall rules, whole-scan cap): artifact-secret-scan-slow-selftest.sh (split for the 2-minute rule)

if [[ -n "${ARTSEL_SHARD_I:-}" ]]; then echo "$n $owned $fail" >"$ARTSEL_STATS"; [[ $fail == 0 ]]; exit $?; fi
echo "artifact-secret-scan-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
