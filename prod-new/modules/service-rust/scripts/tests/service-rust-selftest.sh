#!/usr/bin/env bash
# shellcheck disable=SC2016
# service-rust-selftest.sh: drives scripts/service-rust-check.sh against the real module (green control) and against one or more
# mutations per rule; every case asserts that the mutation APPLIED (a vacuous edit is a failure) and that the check goes RED with
# that rule's name AND the failure message. The wrapper (gates/in-rust.sh) is also driven END TO END against a fake `docker`: the
# signals, the exit codes, the removal by id, the stdin, the garbage cidfile, and a mutation of each behaviour must turn its case red.
# Hermetic (bash, python3, a fake docker); no container is started, no network, the checkout is never written.
#   SELFTEST_CHECK=PATH      run another copy of the check (a neuter lane uses it)
#   SELFTEST_ONLY=REGEX      run only the cases whose call text (rule and label) matches; FAILS when it matches none
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases the full run counts as ok: every dispatch below is exactly
#                            one, plus the scratch-size case and the hook case) and stop; counted by the SAME dispatch calls
#   SELFTEST_ANNOUNCE_ONLY=1 print the `manifest cases:` line and stop
set -uo pipefail
set -E
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHK_REL="scripts/service-rust-check.sh"
if [ -f "$MOD/module.json" ]; then echo "manifest cases: run"; else echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0
CNT="${SELFTEST_COUNT_ONLY:-}"
pass=0; failed=0; JN=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1"; }
# a command that does not exist exits 127: that is a broken harness (a missing tool), never "the check went red" or a silent pass
_err() { if [ "$1" = 127 ]; then failed=$((failed + 1)); echo "FAIL harness: a command was not found at line $2: $3"; fi; }
trap '_err $? $LINENO "$BASH_COMMAND"' ERR
# the scratch root is built from the CANONICAL temp directory (a symlinked or doubled-slash TMPDIR must not change what the cases see)
BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(mktemp -d "$BASE/service-rust-selftest.XXXXXX")"
cleanup() { case $W in "$BASE"/service-rust-selftest.*) rm -rf -- "${W:?}" ;; esac; }
trap cleanup EXIT
: >"$W/stamp"
FIX="$W/fixture"; U="$W/u"
if [ -z "$CNT" ]; then
  mkdir "$FIX"; ( cd "$MOD" && tar -c --exclude=./target --exclude=./.cache --exclude=./.git . ) | ( cd "$FIX" && tar -x )
fi
CHECK_OVERRIDE="${SELFTEST_CHECK:-}"
fresh() { rm -rf "${U:?}"; cp -R "$FIX" "$U"; }
chk() { if [ -n "$CHECK_OVERRIDE" ]; then echo "$CHECK_OVERRIDE"; else echo "$U/$CHK_REL"; fi; }
runchk() { timeout 60 bash "$(chk)" "$@" "$U" 2>&1; }   # runchk [--only RULE]

# sub FILE OLD NEW [all]: literal replace in $U. The anchor must exist (EXACTLY once unless `all`) and sit on a line that is not a comment
# (a mutation that hits a comment, or one of several places, proves nothing). Returns 1 and says why on stderr otherwise.
sub() { python3 -I -B -c '
import sys
f, old, new, every = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "all"
s = open(f, encoding="utf-8").read()
n = s.count(old)
if n == 0:
    print("anchor not found in %s: %r" % (f, old[:60]), file=sys.stderr); sys.exit(1)
if not every and n != 1:
    print("anchor occurs %d times in %s (must be exactly once): %r" % (n, f, old[:60]), file=sys.stderr); sys.exit(1)
def live(at):
    ls = s.rfind(chr(10), 0, at) + 1
    t = s[ls:s.find(chr(10), at) if s.find(chr(10), at) >= 0 else len(s)].lstrip()
    return not (t.startswith("#") or t.startswith("//"))
pos, hits = -1, []
while True:
    pos = s.find(old, pos + 1)
    if pos < 0: break
    hits.append(pos)
if not any(live(h) for h in hits):
    print("anchor sits only in comments of %s: %r" % (f, old[:60]), file=sys.stderr); sys.exit(1)
t = s.replace(old, new) if every else s.replace(old, new, 1)
if t == s:
    print("the mutation changed nothing in %s" % f, file=sys.stderr); sys.exit(1)
open(f, "w", encoding="utf-8").write(t)' "$U/$1" "$2" "$3" "${4:-}"; }

# dispatch DESC FN ARGS: one case; exactly one ok or bad must come out of it
dispatch() {
  local desc=$1; shift
  [ -z "${SELFTEST_ONLY:-}" ] || [[ $desc =~ $SELFTEST_ONLY ]] || return 0
  JN=$((JN + 1))
  [ -z "$CNT" ] || return 0
  local before=$((pass + failed))
  "$@"
  if [ "$((pass + failed))" -ne "$((before + 1))" ]; then failed=$((failed + 1)); echo "FAIL harness: case '$desc' reported $((pass + failed - 1 - before)) results (exactly one is required)"; fi
}

# _verdict RULE LABEL MSG OUT RC: the line `FAIL RULE: ...MSG` is in OUT, the check exited non-zero and did not crash
_verdict() { local rule=$1 label=$2 msg=$3 out=$4 rc=$5
  if [ "$(grep -c 'Traceback' <<<"$out")" != 0 ]; then bad "$rule $label: the check crashed with a traceback: $(head -c 200 <<<"$out")"; return; fi
  if [ "$rc" -ne 0 ] && [ "$(grep -F -e "FAIL $rule:" <<<"$out" | grep -cF -e "$msg")" -ge 1 ]; then ok
    echo "MUTATION-RED: $rule $label"
  else bad "$rule $label: expected RED with '$msg', got rc=$rc: $(grep -F 'FAIL' <<<"$out" | head -c 240)"; fi; }
# mut RULE LABEL FILE OLD NEW MSG: apply the edit to a fresh copy; the rule must go RED with MSG
_mut() { local rule=$1 label=$2 file=$3 old=$4 new=$5 msg=$6 out rc se
  fresh; if ! se="$(sub "$file" "$old" "$new" 2>&1)"; then bad "$rule $label: mutation NOT APPLIED ($se)"; return; fi
  out="$(runchk --only "$rule")"; rc=$?; _verdict "$rule" "$label" "$msg" "$out" "$rc"; }
mut() { dispatch "$1 $2" _mut "$@"; }
# green RULE LABEL FILE OLD NEW: a harmless edit (or a comment mention) must keep the rule GREEN
_green() { local rule=$1 label=$2 file=$3 old=$4 new=$5 out rc se
  fresh; if ! se="$(sub "$file" "$old" "$new" 2>&1)"; then bad "$rule $label: edit NOT APPLIED ($se)"; return; fi
  out="$(runchk --only "$rule")"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(grep -cF 'service-rust-check: ok' <<<"$out")" = 1 ]; then ok; else bad "$rule $label: should stay green, got rc=$rc: $(head -c 200 <<<"$out")"; fi; }
green() { dispatch "$1 $2 stays green" _green "$@"; }
# addf RULE LABEL FILE CONTENT MSG / delf RULE LABEL FILE MSG / lnk RULE LABEL FILE TARGET MSG
_addf() { local rule=$1 label=$2 file=$3 content=$4 msg=$5 out rc
  fresh; [ ! -e "$U/$file" ] || { bad "$rule $label: mutation NOT APPLIED ($file exists)"; return; }
  mkdir -p "$(dirname "$U/$file")"; printf '%s\n' "$content" >"$U/$file"; out="$(runchk --only "$rule")"; rc=$?; _verdict "$rule" "$label" "$msg" "$out" "$rc"; }
addf() { dispatch "$1 $2" _addf "$@"; }
_delf() { local rule=$1 label=$2 file=$3 msg=$4 out rc
  fresh; [ -e "$U/$file" ] || { bad "$rule $label: mutation NOT APPLIED ($file absent)"; return; }
  rm -f "${U:?}/${file:?}"; out="$(runchk --only "$rule")"; rc=$?; _verdict "$rule" "$label" "$msg" "$out" "$rc"; }
delf() { dispatch "$1 $2" _delf "$@"; }
_lnk() { local rule=$1 label=$2 file=$3 target=$4 msg=$5 out rc
  fresh; mkdir -p "$(dirname "$U/$file")"; ln -s "$target" "$U/$file"; out="$(runchk --only "$rule")"; rc=$?; _verdict "$rule" "$label" "$msg" "$out" "$rc"; }
lnk() { dispatch "$1 $2" _lnk "$@"; }

# ---- the control: the real module is green, in full (every rule, self-count included) -----------------------------------------------------
_control() { local out rc; fresh; out="$(runchk)"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(tail -n 1 <<<"$out")" = "service-rust-check: ok" ]; then ok; else bad "control: the module is not green: $(head -c 300 <<<"$out")"; fi; }
dispatch "control full run is green" _control
_declared() { python3 -I -B -c 'import re,sys; m=re.search(r"RULES = \[(.*?)\]", open(sys.argv[1]).read(), re.S); print(" ".join(re.findall(r"\"([a-z-]+)\"", m.group(1))))' "$(chk)"; }
_rules_listed() { local declared listed; fresh
  declared="$(_declared)"
  listed="$(sed -n 's/^#   \([a-z][a-z-]*\)  .*/\1/p' "$(chk)" | tr '\n' ' ' | sed 's/ $//')"
  if [ "$listed" = "$declared" ]; then ok; else bad "the header lists different rules than RULES: [$listed] vs [$declared]"; fi; }
dispatch "meta the header and RULES agree" _rules_listed
_rule_coverage() { local r missing=""; fresh
  for r in $(_declared); do
    [ "$r" = self-count ] && continue
    [ "$(grep -Ec "^(mut|green|addf|delf|lnk) \"?$r\"? |^dispatch \"$r " "$HERE/service-rust-selftest.sh")" -ge 1 ] || missing="$missing $r"
  done
  if [ -z "$missing" ]; then ok; else bad "rules with no mutation case:$missing"; fi; }
dispatch "meta every rule has a mutation case" _rule_coverage

# ---- files, readable, secrets, gitignore -------------------------------------------------------------------------------------------------
delf files "deny.toml is missing" deny.toml "deny.toml is missing"
delf files "the audit gate is missing" gates/audit.sh "gates/audit.sh is missing"
lnk readable "a symlink in src" src/evil.rs /etc/hostname "is a symlink"
_nonutf8() { local out rc; fresh; printf '\377\376bad\n' >"$U/src/bad.bin"; out="$(runchk --only readable)"; rc=$?; _verdict readable "a file that is not UTF-8" "is not UTF-8" "$out" "$rc"; }
dispatch "readable a file that is not UTF-8" _nonutf8
_secret() { local out rc; fresh; { printf '%s' '-----BEGIN RSA '; printf '%s\n' 'PRIVATE KEY-----'; } >"$U/src/k.txt"; out="$(runchk --only secrets)"; rc=$?; _verdict secrets "a private key block" "holds private key material" "$out" "$rc"; }
dispatch "secrets a private key block" _secret
mut gitignore "target/ is not ignored" .gitignore $'target/\n' '' "does not ignore target/"
mut gitignore "a pattern hides src" .gitignore $'.cache/' $'.cache/\nsrc/' "hides a file of the unit"

# ---- image-lock, toolchain, dockerfile ---------------------------------------------------------------------------------------------------
mut image-lock "the base has a tag and no digest" image.lock '@sha256:e6f2cff35d0f309acf8433b4f05878ed77092602c5065cc81801177da0bb3a9c' '' "BASE_IMAGE must be rust:X.Y.Z"
mut image-lock "the base is latest" image.lock 'BASE_IMAGE=rust:1.99.1-bookworm@' 'BASE_IMAGE=rust:latest@' "BASE_IMAGE must be rust:X.Y.Z"
mut image-lock "the base tag is another version" image.lock 'BASE_IMAGE=rust:1.99.1-bookworm@' 'BASE_IMAGE=rust:1.98.0-bookworm@' "is not RUST_VERSION"
mut image-lock "the base is the slim variant" image.lock 'BASE_IMAGE=rust:1.99.1-bookworm@' 'BASE_IMAGE=rust:1.99.1-slim-bookworm@' "slim variant"
mut image-lock "an unknown key" image.lock $'RUST_VERSION=1.99.1\n' $'RUST_VERSION=1.99.1\nEXTRA_IMAGE=x\n' "unknown key EXTRA_IMAGE"
mut image-lock "a hash that is not 64 hex" image.lock 'CARGO_DENY_SHA256_X86_64=f035' 'CARGO_DENY_SHA256_X86_64=zz35' "CARGO_DENY_SHA256_X86_64 must be 64"
mut image-lock "the two archive hashes are equal" image.lock 'CARGO_DENY_SHA256_AARCH64=7058ed596d0c395c793f8b9da2a5f9c1701bcf80988bead0e3774b30fc15b68d' 'CARGO_DENY_SHA256_AARCH64=f035cdae94653ba549241b4ef9e442b35649e9f7f5c1ee462381571763a9ff8c' "hashes are equal"
mut image-lock "the tag does not carry the versions" image.lock 'IMAGE_TAG=svc-rust-gates:1.99.1-deny-0.22.3' 'IMAGE_TAG=svc-rust-gates:local' "must carry RUST_VERSION"
mut image-lock "the promtool image loses its digest" observability/image.lock 'prometheus.digest = sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd' 'prometheus.digest = ' "promtool image must be a tag"
mut toolchain "the channel moves alone" rust-toolchain.toml 'channel = "1.99.1"' 'channel = "1.99.0"' "is not RUST_VERSION"
mut toolchain "clippy is not listed" rust-toolchain.toml 'components = ["clippy", "rustfmt"]' 'components = ["rustfmt"]' "does not list the component clippy"
mut toolchain "the image lacks the bare-metal target" image/Dockerfile 'rustup target add thumbv7em-none-eabi; \' 'true; \' "rustup target add thumbv7em-none-eabi"
mut toolchain "the image does not check the compiler version" image/Dockerfile '[ "$(rustc --version | cut -d'"' '"' -f2)" = "${RUST_VERSION}" ]; \' 'true; \' "rustc --version"
mut dockerfile "FROM names a tag" image/Dockerfile 'FROM ${BASE_IMAGE}' 'FROM rust:latest' "the only FROM"
mut dockerfile "cargo-deny without a checksum" image/Dockerfile 'ADD --checksum=sha256:${CARGO_DENY_SHA256} ' 'ADD ' "cargo-deny must come from ONE"
mut dockerfile "a package manager" image/Dockerfile 'rm -rf /tmp/cargo-deny* ; \' 'rm -rf /tmp/cargo-deny* ; apt-get install -y curl; \' "a package manager"
mut dockerfile "a default for the base" image/Dockerfile $'ARG BASE_IMAGE\nARG RUST_VERSION' $'ARG BASE_IMAGE=rust:latest\nARG RUST_VERSION' "has a default"
mut dockerfile "a label is missing" image/Dockerfile 'io.prod.service-rust.cargo-deny-sha256=' 'io.prod.other=' "label io.prod.service-rust.cargo-deny-sha256 is missing"

# ---- wrapper-shape (the text) --------------------------------------------------------------------------------------------------------------
WR="gates/in-rust.sh"
mut wrapper-shape "the unit is mounted writable" $WR '-v "$unit:/work:ro"' '-v "$unit:/work"' "the unit is mounted read-only"
mut wrapper-shape "the network defaults to bridge" $WR 'net="${RUST_NETWORK:-none}"' 'net="${RUST_NETWORK:-bridge}"' "the network defaults to none"
mut wrapper-shape "the container runs as root" $WR '--user "$(id -u):$(id -g)"' '--user 0:0' "non-root"
mut wrapper-shape "capabilities are kept" $WR '--cap-drop ALL' '--cap-add ALL' "every capability is dropped"
mut wrapper-shape "privileged" $WR '--read-only' '--read-only --privileged' "grants a privilege"
mut wrapper-shape "no pids limit" $WR '--pids-limit 1024' '--pids-limit 100000' "a pids limit"
mut wrapper-shape "a container name" $WR '--init --cidfile' '--init --name in-rust-x --cidfile' "names or detaches a container"
mut wrapper-shape "the cidfile guard is not canonical" $WR 'case "$(cd "$cidd" && pwd -P)/" in' 'case "$(cd "$cidd" && pwd)/" in' "canonical TMPDIR guard"
mut wrapper-shape "the id is not validated" $WR '[[ $id =~ ^[0-9a-f]{64}$ ]]' '[[ -n $id ]]' "validated as 64 lowercase hex"
mut wrapper-shape "removal by name" $WR 'docker rm -f "$id" >/dev/null 2>&1' 'docker rm -f in-rust >/dev/null 2>&1' "removed by id"
mut wrapper-shape "no EXIT trap" $WR 'trap cleanup EXIT' 'true' "removed on every exit"
mut wrapper-shape "the client runs without stdin" $WR '"$@" <&0 &' '"$@" </dev/null &' "background job with the caller's stdin"
mut wrapper-shape "TERM does not exit 143" $WR "trap 'on_signal 143' TERM" "trap 'on_signal 1' TERM" "TERM exits 143"
mut wrapper-shape "a second signal does not exit at once" $WR 'trap "exit $1" TERM INT' 'trap "" TERM INT' "a second signal exits at once"
mut wrapper-shape "the exit code is dropped" $WR $'rc=0\nrun_fg "${cmd[@]}" || rc=$?\nexit "$rc"' $'rc=0\nrun_fg "${cmd[@]}" || rc=$?\nexit 0' "the exit code is preserved"
mut wrapper-shape "the offline cache is writable" $WR 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")' 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry")' "READ-ONLY"
mut wrapper-shape "the offline gates mount the whole cache" $WR 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")' 'cache_mount=(-v "$unit/.cache:/work/.cache")' "READ-ONLY"
mut wrapper-shape "the networked gates lose the writable cache" $WR 'cache_mount=(-v "$unit/.cache:/work/.cache")' 'cache_mount=(-v "$unit/.cache:/work/.cache:ro")' "writable cache"
mut wrapper-shape "an extra cache mount" $WR '-v "$unit:/work:ro" "${cache_mount[@]}"' '-v "$unit:/work:ro" -v "$unit/.cache:/work/.cache" "${cache_mount[@]}"' "two cache_mount lines"
mut wrapper-shape "the Dockerfile hash is a CRC" $WR 'if command -v sha256sum >/dev/null 2>&1; then dfsum="$(sha256sum <"$unit/image/Dockerfile" | cut -d'"' '"' -f1)"' 'if command -v sha256sum >/dev/null 2>&1; then dfsum="$(cksum <"$unit/image/Dockerfile" | cut -d'"' '"' -f1)"' "cksum"
mut wrapper-shape "target is a bind mount" $WR '--tmpfs "/work/target:rw,exec,nosuid,size=3g,' '-v "$unit/target:/work/target" --tmpfs "/work/x:rw,exec,nosuid,size=3g,' "target/ is a tmpfs"

# ---- container-starts ----------------------------------------------------------------------------------------------------------------------
mut container-starts "a docker run in a recipe" Makefile $'gate-fmt:\n\t$(IN_RUST) cargo fmt --all --check' $'gate-fmt:\n\tdocker run --rm rust:latest cargo fmt --all --check' "only gates/in-rust.sh may"
mut container-starts "a compose run in a gate" gates/audit.sh 'echo "audit: ok"' 'docker compose run --rm gates; echo "audit: ok"' "only gates/in-rust.sh may"
mut container-starts "a docker create in a workflow step" .github/workflows/rust-unit.yml $'        run: make gates' $'        run: docker create rust:latest' "only gates/in-rust.sh may"
mut container-starts "a run across a line break" gates/run-tests.sh 'tail -n 40 "$log"' $'docker \\\n  run --rm x\ntail -n 40 "$log"' "only gates/in-rust.sh may"
mut container-starts "removal by name in a gate" gates/audit.sh 'echo "audit: ok"' 'docker rm -f svc-gates; echo "audit: ok"' "removes a docker object"
mut container-starts "an image build outside the wrapper" Makefile $'image:\n\t$(IN_RUST) --build-image' $'image:\n\tdocker build -t x image' "builds or pulls an image"
mut container-starts "a variable-held docker binary" Makefile $'gate-fmt:\n\t$(IN_RUST) cargo fmt --all --check' $'gate-fmt:\n\t"$$DOCKER" run --rm x' "only gates/in-rust.sh may"
green container-starts "a comment that names docker run" gates/audit.sh 'set -euo pipefail' $'set -euo pipefail\n# docker run is only in in-rust.sh'

# ---- gates-wired, tests-judged, audit-gate ---------------------------------------------------------------------------------------------------
CL='$(IN_RUST) cargo clippy --workspace --locked --all-targets -- -D warnings'
mut gates-wired "clippy without -D warnings" Makefile "$CL" '$(IN_RUST) cargo clippy --workspace --locked --all-targets' "gate-clippy must run"
mut gates-wired "clippy allows a lint" Makefile "$CL" "$CL -A clippy::all" "lowers a lint level"
mut gates-wired "fmt without --check" Makefile '$(IN_RUST) cargo fmt --all --check' '$(IN_RUST) cargo fmt --all' "gate-fmt must be exactly"
mut gates-wired "the tests can fail silently" Makefile $'gate-test:\n\tgates/run-tests.sh' $'gate-test:\n\tgates/run-tests.sh || true' "gate-test must be exactly"
mut gates-wired "a recipe line that cannot fail" Makefile $'audit:\n\tgates/audit.sh' $'audit:\n\t-gates/audit.sh' "audit must be exactly"
mut gates-wired "the audit is dropped from gates" Makefile 'gates: rules gate-fmt gate-clippy gate-build gate-test audit' 'gates: rules gate-fmt gate-clippy gate-build gate-test' '`gates` must depend on'
mut gates-wired "the gates run in another order" Makefile 'gates: rules gate-fmt gate-clippy gate-build gate-test audit' 'gates: rules gate-clippy gate-fmt gate-build gate-test audit' '`gates` must depend on'
mut gates-wired "cargo outside the wrapper" Makefile '$(IN_RUST) cargo build --workspace --locked' '$(IN_RUST) true; cargo build --workspace --locked' "gate-build must be exactly"
mut gates-wired "the build asks for network" Makefile $'gate-build:\n\t$(IN_RUST) cargo build --workspace --locked' $'gate-build:\n\tRUST_NETWORK=bridge $(IN_RUST) cargo build --workspace --locked' "gate-build must be exactly"
mut gates-wired "the tests ask for network" gates/run-tests.sh '"$unit/gates/in-rust.sh" cargo test' 'RUST_NETWORK=bridge "$unit/gates/in-rust.sh" cargo test' "asks for network"
mut gates-wired "gates is not phony" Makefile '.PHONY: check-fast check-nostd verify fmt image fetch rules gate-fmt gate-clippy gate-build gate-test audit gates' '.PHONY: check-fast check-nostd verify fmt image fetch rules gate-fmt gate-clippy gate-build gate-test audit' "not declared .PHONY"
mut tests-judged "the floor is zero" gates/run-tests.sh 'MIN_TESTS=130' 'MIN_TESTS=0' "MIN_TESTS must be a number of at least 1"
mut tests-judged "an ignored test passes" gates/run-tests.sh '[ "$ignored" != 0 ] ||' '[ 0 != 0 ] ||' "an ignored test fails the gate"
mut tests-judged "the cargo exit code is not judged" gates/run-tests.sh '[ "$rc" = 0 ] ||' 'true ||' "own exit code is judged first"
mut tests-judged "no verdict line passes" gates/run-tests.sh '[ "$binaries" -lt 1 ] ||' '[ 0 -lt 1 ] ||' "no verdict line at all"
mut audit-gate "an advisory is waived" deny.toml 'ignore = []' 'ignore = ["RUSTSEC-2099-0001"]' "ignore is not empty"
mut audit-gate "a git source is allowed" deny.toml 'allow-git = []' 'allow-git = ["https://github.com/x/y"]' "must deny unknown registries and git sources"
mut audit-gate "yanked is allowed" deny.toml 'yanked = "deny"' 'yanked = "allow"' 'yanked = "deny"'
mut audit-gate "a wildcard license" deny.toml 'allow = ["MIT", "Apache-2.0"]' 'allow = ["MIT", "*"]' "plain allow list"
mut audit-gate "the clean verdict is not required" gates/audit.sh "'^advisories ok, bans ok, licenses ok, sources ok\$'" "'^advisories'" "clean verdict of all four checks"
mut audit-gate "the audit checks only advisories" gates/audit.sh 'cargo deny --locked check 2>&1' 'cargo deny --locked check advisories 2>&1' "narrows the check"
mut audit-gate "a failed fetch is swallowed" gates/audit.sh 'cargo deny --locked check 2>&1)" || {' 'cargo deny --locked check 2>&1 || true)" || {' "narrows the check"
mut audit-gate "the offline message is gone" gates/audit.sh 'could not be fetched' 'failed' "an offline run says why it failed"

# ---- workflow-shape --------------------------------------------------------------------------------------------------------------------------
WF=.github/workflows/rust-unit.yml
mut workflow-shape "an action by tag" $WF 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2' 'actions/checkout@v4' "is not pinned by a 40-hex commit SHA"
mut workflow-shape "a schedule" $WF $'  workflow_call:' $'  schedule:\n    - cron: "0 3 * * *"\n  workflow_call:' "defines a schedule"
mut workflow-shape "a writable permission" $WF $'permissions:\n  contents: read' $'permissions:\n  contents: write' "only permission must be"
mut workflow-shape "job-level permissions" $WF $'    timeout-minutes: 30' $'    timeout-minutes: 30\n    permissions:\n      contents: read' "only permission must be"
mut workflow-shape "pull_request_target" $WF $'on:\n  pull_request:' $'on:\n  pull_request_target:' "pull_request_target"
mut workflow-shape "a secret" $WF $'        run: make image' $'        env:\n          T: ${{ secrets.TOKEN }}\n        run: make image' "references secrets"
mut workflow-shape "a path is missing" $WF $'  pull_request:\n    paths:\n      - "Cargo.toml"\n      - "Cargo.lock"\n      - "rust-toolchain.toml"\n      - "rustfmt.toml"\n      - "clippy.toml"\n      - "deny.toml"\n' $'  pull_request:\n    paths:\n      - "Cargo.toml"\n      - "Cargo.lock"\n      - "rust-toolchain.toml"\n      - "rustfmt.toml"\n      - "clippy.toml"\n' "paths filter lacks deny.toml"
mut workflow-shape "the gates step is gone" $WF $'        run: make gates' $'        run: echo hi' 'no step runs `make gates`'
mut workflow-shape "a failing step is allowed" $WF $'        run: make fetch' $'        continue-on-error: true\n        run: make fetch' "can fail without failing the job"
mut workflow-shape "the cache is saved at the end of the job" $WF 'actions/cache/restore@0400d5f644dc74513175e3cd8d07132dd4860809' 'actions/cache@0400d5f644dc74513175e3cd8d07132dd4860809' "use actions/cache/restore"
mut workflow-shape "the cache is never saved after the fetch" $WF 'actions/cache/save@0400d5f644dc74513175e3cd8d07132dd4860809' 'actions/cache/restore@0400d5f644dc74513175e3cd8d07132dd4860809' "saved right after it"
mut workflow-shape "the token stays in the tree" $WF 'persist-credentials: false' 'persist-credentials: true' "keeps the token"
mut workflow-shape "an untrusted expression in a script" $WF $'        run: make gates' $'        run: echo ${{ github.head_ref }} && make gates' "untrusted expression"

# ---- recovery-rules (the template's own promises; the Rust tests prove the behaviour, the rule proves they stay wired) ----------------------------
APP=crates/app/src/ledger.rs; DOM=crates/domain/src/recovery.rs
mut recovery-rules "the claim is not atomic" $APP 'let claimed = self.recovery.compare_exchange(' 'let claimed = self.recovery.fetch_add(0,' "claim"
mut recovery-rules "a second recovery is not refused" $APP 'return Err(RecoverError::NotAllowed(RecoveryState::from_code(seen)));' 'let _ = seen;' "claim"
mut recovery-rules "the state is set before the journal is read" $APP 'let result = self.rebuild();' $'self.recovery.store(RecoveryState::Recovered.code(), Ordering::SeqCst);\n        let result = self.rebuild();' "marked Recovered/Failed before"
mut recovery-rules "a failure is not terminal" $APP 'Err(_) => (RecoveryState::Failed, "failed", 0),' 'Err(_) => (RecoveryState::Unrecovered, "failed", 0),' "Failed (terminal)"
mut recovery-rules "readiness is a negative test" $APP 'self.recovery.load(Ordering::SeqCst) == RecoveryState::Recovered.code()' 'self.recovery.load(Ordering::SeqCst) != RecoveryState::Failed.code()' "POSITIVE test"
mut recovery-rules "a command is served before recovery" $APP $'        self.require_recovered()?;\n        let event = Event::new(EventId::new(id)?, kind, units)?;' $'        let event = Event::new(EventId::new(id)?, kind, units)?;' "nothing is served before recovery"
mut recovery-rules "the snapshot is served before recovery" $APP $'        self.require_recovered()?;\n        Ok(self.store.read()?)' $'        Ok(self.store.read()?)' "nothing is served before recovery"
mut recovery-rules "a corrupt journal is defaulted away" $APP 'let rebuilt = recover(&entries).map_err(RecoverError::Corrupt)?;' 'let rebuilt = recover(&entries).unwrap_or_default();' "map a corrupt journal"
mut recovery-rules "a corrupt entry is skipped" $DOM $'Kind::parse(&entry.kind)) else {\n            return Err(fail(Fault::Malformed));' $'Kind::parse(&entry.kind)) else {\n            continue;' "skips, defaults or swallows"
mut recovery-rules "a repeated id is accepted" $DOM 'Ok(Outcome::Duplicate) => return Err(fail(Fault::Repeated)),' 'Ok(Outcome::Duplicate) => {}' "does not fail recovery for a repeated id"
mut recovery-rules "an unknown kind is defaulted" $DOM 'Kind::parse(&entry.kind)' 'Kind::parse(&entry.kind).or(Some(Kind::Deposit))' "skips, defaults or swallows"
mut recovery-rules "the message carries the amount" $DOM 'write!(f, " {what}; refusing to serve a partial ledger")' 'write!(f, " {what}; units {}", 0)' "never an amount"
mut recovery-rules "the message loses the index" $DOM 'write!(f, "journal is corrupt: entry {}", self.index)?;' 'write!(f, "journal is corrupt: entry {}", 0)?;' "name the index and the id"
mut recovery-rules "the process listens before it recovers" src/main.rs $'    if let Err(e) = boot::recover_or_refuse(&ledger) {\n        return Ok(Ended::Refused(e));\n    }' '' "BEFORE it binds"
mut recovery-rules "readiness is 200 before recovery" crates/adapter/src/http.rs 'Route::Ready if self.ledger.ready() => Reply::text("readyz", 200, "ready\n"),' 'Route::Ready if true => Reply::text("readyz", 200, "ready\n"),' "/readyz"
mut recovery-rules "a recovery test is renamed away" crates/app/tests/recovery.rs 'fn recovery_is_not_retried_after_a_failure()' 'fn recovery_may_be_retried_after_a_failure()' "lacks the test recovery_is_not_retried_after_a_failure"
mut recovery-rules "the refusal is not one line" crates/platform/src/boot.rs 'replace([' 'replace_all([' "ONE stderr line"

# ---- placement, copy, self-count ---------------------------------------------------------------------------------------------------------------
_modmut() { local label=$1 old=$2 new=$3 rule=$4 msg=$5 out rc se
  fresh; if ! se="$(sub module.json "$old" "$new" 2>&1)"; then bad "$rule $label: mutation NOT APPLIED ($se)"; return; fi
  out="$(runchk --only "$rule")"; rc=$?; _verdict "$rule" "$label" "$msg" "$out" "$rc"; }
dispatch "placement scripts are not excluded" _modmut "scripts are not excluded" '    "scripts/**"' '    "nothing/**"' placement "must exclude scripts/**"
dispatch "placement the workflow is placed apart from .github" _modmut "the workflow is placed apart from .github" '".github/**": "unit",' '".github/**": "unit", ".github/workflows/rust-unit.yml": "root",' placement "must place .github/** in the unit"
dispatch "placement a gate file is not placed" _modmut "a gate file is not placed" '"image.lock": "unit"' '"image.lock": "root"' placement "does not place image.lock"
_copymut() { local out rc; fresh; printf '\n# drift\n' >>"$U/gates/unit-check.sh"; out="$(runchk --only copy)"; rc=$?; _verdict copy "the unit copy drifts" "not byte-identical" "$out" "$rc"; }
dispatch "copy the unit copy drifts from the module copy" _copymut
_crash() { local out rc; fresh
  python3 -I -B -c '
import sys
for f in sys.argv[1:]:
    s = open(f).read(); a = "    for rel in REQUIRED:\n        if not os.path.isfile"
    assert s.count(a) == 1
    open(f, "w").write(s.replace(a, "    1 / 0\n" + a))' "$U/gates/unit-check.sh" "$U/scripts/service-rust-check.sh"
  out="$(timeout 60 bash "$U/scripts/service-rust-check.sh" "$U" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ "$(grep -cF 'FAIL files: internal error' <<<"$out")" = 1 ] && [ "$(grep -cF 'FAIL self-count: rule files did not reach its end' <<<"$out")" = 1 ] && [ "$(grep -cF Traceback <<<"$out")" = 0 ]; then ok
    echo "MUTATION-RED: a crashing rule"
  else bad "a crashing rule: expected 'internal error' and a self-count failure, no traceback; got rc=$rc: $(head -c 240 <<<"$out")"; fi; }
dispatch "self-count a crashing rule is a failure" _crash

# ---- the wrapper, END TO END against a fake docker ------------------------------------------------------------------------------------------
# The fake never starts anything. `image inspect` answers the labels the wrapper wants; `run` writes an id (or garbage, or nothing) to
# the --cidfile it was given and then exits with FAKE_RC, sleeps (honouring TERM), ignores TERM, or copies stdin; `rm` is logged.
FAKE_ID="$(printf 'ab%.0s' $(seq 1 32))"
mkfake() { mkdir -p "$W/fakebin"; cat >"$W/fakebin/docker" <<'FAKE'
#!/usr/bin/env bash
log="${FAKE_LOG:?}"
case "$1" in
  image) printf '%s\n' "$FAKE_LABELS"; exit 0 ;;
  build) printf 'build %s\n' "$*" >>"$log"; exit 0 ;;
  rm) printf 'rm %s\n' "${*:2}" >>"$log"; exit 0 ;;
  run)
    cf=""; prev=""
    for a in "$@"; do [ "$prev" = --cidfile ] && cf=$a; prev=$a; done
    printf 'run %s\n' "$*" >>"$log"
    echo $$ >"${FAKE_PIDFILE:-/dev/null}"
    case "${FAKE_CID:-good}" in good) printf '%s' "$FAKE_ID" >"$cf" ;; garbage) printf 'x; rm -rf /' >"$cf" ;; none) ;; esac
    case "${FAKE_MODE:-exit}" in
      sleep) trap 'echo termed >>"$log"; exit 0' TERM; : >"$FAKE_READY"; while :; do /bin/sleep 0.1; done ;;
      ignore) trap '' TERM INT; : >"$FAKE_READY"; while :; do /bin/sleep 0.1; done ;;
      stdin) cat >"$FAKE_STDIN"; exit 0 ;;
      *) exit "${FAKE_RC:-0}" ;;
    esac ;;
esac
FAKE
  # a `sleep` that the TEST steps (the wrapper's 10 s grace loop sleeps through PATH): with FAKE_TICKS it counts the call and blocks on "$FAKE_TICKS.go", so the
  # grace is advanced by events, never by the clock; without it, the real sleep
  cat >"$W/fakebin/sleep" <<'TICK'
#!/usr/bin/env bash
[ -n "${FAKE_TICKS:-}" ] || exec /bin/sleep "$@"
echo $(( $(cat "$FAKE_TICKS" 2>/dev/null || echo 0) + 1 )) >"$FAKE_TICKS"
while [ ! -e "$FAKE_TICKS.go" ]; do /bin/sleep 0.02; done; rm -f "$FAKE_TICKS.go"
TICK
  chmod +x "$W/fakebin/docker" "$W/fakebin/sleep"; }
# the labels the wrapper compares, computed the way the wrapper reads them
labels() { local base sha arch df
  base="$(sed -n 's/^BASE_IMAGE=//p' "$U/image.lock")"
  case "$(uname -m)" in x86_64|amd64) arch=X86_64 ;; *) arch=AARCH64 ;; esac
  sha="$(sed -n "s/^CARGO_DENY_SHA256_$arch=//p" "$U/image.lock")"
  df="$(sha256sum <"$U/image/Dockerfile" 2>/dev/null || shasum -a 256 <"$U/image/Dockerfile")"; df="${df%% *}"
  printf '%s %s %s sha256:%s' "$base" "$sha" "$df" "$(printf 'cd%.0s' $(seq 1 32))"; }
# wrap ARGS...: the wrapper in the foreground with the fake docker first on PATH; the exit code is the wrapper's
wrap() { FAKE_LOG="$W/fake.log" FAKE_ID="$FAKE_ID" FAKE_LABELS="${FAKE_LABELS:-$(labels)}" FAKE_PIDFILE="$W/fake.pid" PATH="$W/fakebin:$PATH" TMPDIR="$W/tmp" bash "$U/gates/in-rust.sh" "$@"; }
# launch ARGS...: the wrapper in the BACKGROUND with SIGINT NOT ignored (a background job of a non-interactive shell ignores it, and an ignored
# signal cannot be trapped, so an INT case would test nothing). Sets LPID: it is not printed, because `$(...)` would make the job a grandchild
LPID=""
launch() {
  FAKE_LOG="$W/fake.log" FAKE_ID="$FAKE_ID" FAKE_LABELS="$(labels)" FAKE_PIDFILE="$W/fake.pid" PATH="$W/fakebin:$PATH" TMPDIR="$W/tmp" \
    python3 -I -B -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("bash", ["bash"] + sys.argv[1:])' "$U/gates/in-rust.sh" "$@" >"$W/out" 2>&1 &
  LPID=$!; }
fresh_wrapper() { fresh; mkfake; rm -f "${W:?}/fake.log" "${W:?}/ready" "${W:?}/fake.pid"; : >"$W/fake.log"; rm -rf "${W:?}/tmp"; mkdir "$W/tmp"; }
await_ready() { local i; for ((i = 0; i < 100; i++)); do [ -e "$W/ready" ] && return 0; kill -0 "$LPID" 2>/dev/null || { [ -e "$W/ready" ]; return; }; /bin/sleep 0.1; done; return 1; }   # stops once the wrapper is gone, after one final look
reap() { local p; p="$(cat "$W/fake.pid" 2>/dev/null)"; if [[ $p =~ ^[0-9]+$ ]] && kill -0 "$p" 2>/dev/null; then kill -KILL "$p" 2>/dev/null; fi; true; }
leftovers() { find "$W/tmp" -mindepth 1 -maxdepth 1 | head -n 1; }
removed_by_id() { [ "$(grep -c "^rm -f $FAKE_ID\$" "$W/fake.log")" = 1 ] && [ "$(grep -c '^rm ' "$W/fake.log")" = 1 ]; }
# each probe returns 0 when the wrapper behaves, non-zero when it does not (a control asserts 0, a mutation case asserts non-zero)
dyn_exit() { fresh_wrapper; local rc=0; FAKE_RC=7 wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 7 ] && removed_by_id && [ -z "$(leftovers)" ]; }
dyn_signal() { # SIGNAL EXPECTED-RC: the container is removed BY ID, the code is the signal's, the cidfile directory is gone
  fresh_wrapper; local rc=0 r=0
  FAKE_MODE=sleep FAKE_READY="$W/ready" launch true
  if ! await_ready; then kill -KILL "$LPID" 2>/dev/null; reap; return 2; fi
  kill -"$1" "$LPID"; wait "$LPID" || rc=$?   # no wall bound: the verdict is rc, the order of the rm and the leftovers (a wrapper that never exits hangs here and the suite budget catches it)
  [ "$rc" = "$2" ] && removed_by_id && [ -z "$(leftovers)" ] || r=1
  reap; return "$r"; }
dyn_second() { # a second signal while the client ignores the first: the wrapper exits at once with the FIRST signal's code. EVENTS, not a clock: the grace loop's
  # sleep is stepped by the test (fakebin/sleep); after INT the wrapper sits in tick 1, TERM is sent, tick 1 is released: a wrapper that honours the second signal
  # exits (no tick 2); one that ignores it starts tick 2 (the 10 s grace would run on). 20 s of polling only ends a hang.
  fresh_wrapper; local rc=0 r=0 i alive=1
  rm -f "$W/ticks" "$W/ticks.go"
  FAKE_TICKS="$W/ticks" FAKE_MODE=ignore FAKE_READY="$W/ready" launch true
  if ! await_ready; then kill -KILL "$LPID" 2>/dev/null; reap; return 2; fi
  kill -INT "$LPID"
  for ((i = 0; i < 200; i++)); do [ -s "$W/ticks" ] && break; kill -0 "$LPID" 2>/dev/null || break; /bin/sleep 0.1; done   # a dead wrapper ends the wait; the check below is the final look
  [ -s "$W/ticks" ] || { kill -KILL "$LPID" 2>/dev/null; reap; return 2; }
  kill -TERM "$LPID"; : >"$W/ticks.go"
  for ((i = 0; i < 200; i++)); do
    kill -0 "$LPID" 2>/dev/null || { alive=0; break; }
    [ "$(cat "$W/ticks")" -ge 2 ] && break
    /bin/sleep 0.1
  done
  if [ "$alive" = 1 ]; then kill -KILL "$LPID" 2>/dev/null; : >"$W/ticks.go"; wait "$LPID" 2>/dev/null; reap; return 1; fi
  wait "$LPID" || rc=$?
  [ "$rc" = 130 ] && [ "$(cat "$W/ticks")" = 1 ] && removed_by_id || r=1
  reap; return "$r"; }
dyn_garbage() { fresh_wrapper; local rc=0; FAKE_CID=garbage wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] && [ "$(grep -c '^rm ' "$W/fake.log")" = 0 ] && [ -z "$(leftovers)" ]; }
dyn_stdin() { fresh_wrapper; local rc=0; printf 'piped-in' | FAKE_MODE=stdin FAKE_STDIN="$W/stdin.out" wrap cat >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$W/stdin.out" 2>/dev/null)" = piped-in ]; }
dyn_flags() { fresh_wrapper; wrap cargo test >/dev/null 2>&1; local line f; line="$(grep '^run ' "$W/fake.log")"
  for f in '--network none' '--read-only' '--cap-drop ALL' 'no-new-privileges' '--cpus 2' '--memory 4g' '--pids-limit 1024' ':/work:ro' 'CARGO_NET_OFFLINE=true' "--user $(id -u):$(id -g)" "--cidfile $W/tmp/in-rust-cid."; do
    case $line in *"$f"*) ;; *) return 1 ;; esac
  done; return 0; }
dyn_cache() { # the cache mount mode per gate: offline gates get the registry READ-ONLY under a tmpfs CARGO_HOME, the two networked gates the writable cache
  fresh_wrapper; local off on
  wrap cargo test >/dev/null 2>&1; off="$(grep '^run ' "$W/fake.log" | tail -n 1)"
  RUST_NETWORK=bridge wrap cargo fetch >/dev/null 2>&1; on="$(grep '^run ' "$W/fake.log" | tail -n 1)"
  case $off in *"/.cache/cargo/registry:/tmp/cargo-home/registry:ro"*"CARGO_HOME=/tmp/cargo-home"*|*"CARGO_HOME=/tmp/cargo-home"*"/.cache/cargo/registry:/tmp/cargo-home/registry:ro"*) ;; *) return 1 ;; esac
  case $off in *"/work/.cache"*) return 1 ;; esac
  case $on in *"/.cache:/work/.cache "*"CARGO_HOME=/work/.cache/cargo"*|*"CARGO_HOME=/work/.cache/cargo"*"/.cache:/work/.cache "*) ;; *) return 1 ;; esac
  case $on in *":/work/.cache:ro"*) return 1 ;; esac
  return 0; }
dyn_dfsum() { fresh_wrapper; local rc=0 lab l1 l2 l4; read -r l1 l2 _ l4 <<<"$(labels)"; lab="$l1 $l2 $(printf '1%.0s' $(seq 1 64)) $l4"
  FAKE_LABELS="$lab" wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && [ "$(grep -c '^run ' "$W/fake.log")" = 0 ]; }
dyn_refusals() { fresh_wrapper; local e rc
  # a bad network and a TMPDIR inside the unit: exit 2 and nothing started
  for e in "RUST_NETWORK=host" "TMPDIR=$U"; do
    rc=0; env "$e" FAKE_LOG="$W/fake.log" FAKE_ID="$FAKE_ID" FAKE_LABELS="$(labels)" PATH="$W/fakebin:$PATH" bash "$U/gates/in-rust.sh" true >/dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ] || return 1
  done
  # an unpinned base
  sed -i.bak 's/@sha256:[0-9a-f]\{64\}//' "$U/image.lock"; rc=0; FAKE_LABELS=x wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || return 1
  cp "$FIX/image.lock" "$U/image.lock"
  # a symlinked .cache
  ln -s "$W" "$U/.cache"; rc=0; wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && [ "$(grep -c '^run ' "$W/fake.log")" = 0 ]; }
dyn_wronglabel() { fresh_wrapper; local rc=0 lab; lab="$(labels)"; lab="rust:other@sha256:$(printf '00%.0s' $(seq 1 32)) ${lab#* }"
  FAKE_LABELS="$lab" wrap true >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && [ "$(grep -c '^run ' "$W/fake.log")" = 0 ]; }
# control cases: the behaviour holds in the real wrapper
_dyn_ok() { local name=$1; shift; if "$@"; then ok; else bad "wrapper-run $name: the real wrapper does not behave"; fi; }
dispatch "wrapper-run exit code and removal by id" _dyn_ok "exit code and removal by id" dyn_exit
dispatch "wrapper-run TERM exits 143 and removes by id" _dyn_ok "TERM" dyn_signal TERM 143
dispatch "wrapper-run INT exits 130 and removes by id" _dyn_ok "INT" dyn_signal INT 130
dispatch "wrapper-run a second signal exits at once with the first code" _dyn_ok "second signal" dyn_second
dispatch "wrapper-run a garbage cidfile removes nothing" _dyn_ok "garbage cidfile" dyn_garbage
dispatch "wrapper-run stdin reaches the client" _dyn_ok "stdin" dyn_stdin
dispatch "wrapper-run the docker command carries every limit" _dyn_ok "flags" dyn_flags
dispatch "wrapper-run refusals exit 2 and start nothing" _dyn_ok "refusals" dyn_refusals
dispatch "wrapper-run the cache is read-only offline and writable only with network" _dyn_ok "cache modes" dyn_cache
dispatch "wrapper-run an image built from another Dockerfile is refused" _dyn_ok "dockerfile hash" dyn_dfsum
dispatch "wrapper-run an image built from another lock is refused" _dyn_ok "wrong label" dyn_wronglabel
# mutation cases: break ONE behaviour in the wrapper, the same probe must go RED. The probe copies $FIX to $U itself, so the mutated wrapper
# is parked in $FIX for the length of the case and the original put back afterwards.
_dyn_red() { local name=$1 old=$2 new=$3 probe=$4 se r=0; shift 4
  fresh; if ! se="$(sub gates/in-rust.sh "$old" "$new" 2>&1)"; then bad "wrapper-run mutation $name: NOT APPLIED ($se)"; return; fi
  # p693 guard: the mutated wrapper must parse; a script that does not parse fails the probe too, which the check below would call RED.
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  bash -n "$U/gates/in-rust.sh" 2>/dev/null || { bad "wrapper-run mutation $name: the mutant wrapper does not parse (guard); not counted as caught"; return; }
  # p693 POSITIVE: the parked mutant is EXACTLY the shipped wrapper with the one replacement (nothing emptied, neutered or appended), measured on the file the probe will run
  _po=$(cat "$FIX/gates/in-rust.sh"; printf x); _pm=$(cat "$U/gates/in-rust.sh"; printf x)
  shopt -u patsub_replacement 2>/dev/null; [ "${_po/"$old"/$new}" = "$_pm" ] || { bad "wrapper-run mutation $name: the mutant wrapper is not exactly the one replacement (guard); not counted as caught"; return; }
  cp "$FIX/gates/in-rust.sh" "$W/orig.sh"; cp "$U/gates/in-rust.sh" "$FIX/gates/in-rust.sh"
  "$probe" "$@" || r=$?
  cp "$W/orig.sh" "$FIX/gates/in-rust.sh"
  if [ "$r" -ne 0 ]; then echo "MUTATION-RED: wrapper-run $name"; fi
  if [ "$r" -ne 0 ]; then ok; else bad "wrapper-run mutation $name: the probe stayed GREEN"; fi; }
red() { dispatch "wrapper-run mutation $1" _dyn_red "$@"; }
red "removal by name" 'docker rm -f "$id" >/dev/null 2>&1' 'docker rm -f in-rust-gate >/dev/null 2>&1' dyn_signal TERM 143
red "the container is not removed on exit" 'trap cleanup EXIT' 'true' dyn_signal TERM 143
red "TERM exits with another code" "trap 'on_signal 143' TERM" "trap 'on_signal 1' TERM" dyn_signal TERM 143
red "INT exits with another code" "trap 'on_signal 130' INT" "trap 'on_signal 2' INT" dyn_signal INT 130
red "a second signal waits" 'trap "exit $1" TERM INT' 'trap "" TERM INT' dyn_second
red "the first signal's code is lost" 'trap "exit $1" TERM INT' 'trap "exit 143" TERM INT' dyn_second
red "stdin is dropped" '"$@" <&0 &' '"$@" </dev/null &' dyn_stdin
red "the exit code is dropped" $'rc=0\nrun_fg "${cmd[@]}" || rc=$?\nexit "$rc"' $'rc=0\nrun_fg "${cmd[@]}" || rc=$?\nexit 0' dyn_exit
red "the id is not validated" '[[ $id =~ ^[0-9a-f]{64}$ ]]' '[[ -n $id ]]' dyn_garbage
red "the label check is gone" '"${labels%% *}" != "$base"' '"x" != "x"' dyn_wronglabel
red "the offline cache is writable" 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")' 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry")' dyn_cache
red "the offline gates mount the whole cache" 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")' 'cache_mount=(-v "$unit/.cache:/work/.cache")' dyn_cache
red "a networked gate gets a read-only cache" 'cache_mount=(-v "$unit/.cache:/work/.cache")' 'cache_mount=(-v "$unit/.cache:/work/.cache:ro")' dyn_cache
red "the Dockerfile hash is not compared" '"$(printf '"'%s'"' "$labels" | cut -d'"' '"' -f3)" != "$dfsum"' '"x" != "x"' dyn_dfsum
red "the network flag is dropped" '--network "$net"' '--network bridge' dyn_flags
red "the read-only unit mount is dropped" '-v "$unit:/work:ro"' '-v "$unit:/work"' dyn_flags
red "the canonical TMPDIR guard is dropped" 'case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*)' 'case "$(cd "$cidd" && pwd -P)/" in "/nonexistent-never"/*)' dyn_refusals

# ---- the run's own invariants (counted) ------------------------------------------------------------------------------------------------------
if [ -n "${SELFTEST_ONLY:-}" ] && [ "$JN" = 0 ]; then failed=$((failed + 1)); echo "FAIL harness: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; fi
if [ -n "$CNT" ]; then
  if [ -z "${SELFTEST_ONLY:-}" ]; then echo "would run: $((JN + 2)) ok"; else echo "would run: $JN ok"; fi
  [ "$failed" -eq 0 ]; exit $?
fi
if [ -z "${SELFTEST_ONLY:-}" ]; then
  # the scratch stays small: no case may copy a cache or a build output
  kb="$(du -sk "$W" | cut -f1)"
  if [ "$kb" -lt 51200 ]; then ok; else bad "selftest scratch is ${kb} KB (limit 51200): a case copied a cache or build output"; fi
  # the hook is the run: `would run: N ok` equals the number of results this run makes (this case included), asked of the SAME file
  hook="$(SELFTEST_COUNT_ONLY=1 SELFTEST_CHECK="$CHECK_OVERRIDE" bash "${BASH_SOURCE[0]}" | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [ "$hook" = "$((pass + failed + 1))" ]; then ok; else bad "the count hook says '$hook', this run made $((pass + failed + 1)) results (the hook would lie)"; fi
  # nothing visible to a checkout was written: no file of the module changed since this run started
  chg="$(find "$MOD" -type f -newer "$W/stamp" ! -path '*/.cache/*' ! -path '*/target/*' ! -path '*/.git/*' | head -n 3)"
  if [ -n "$chg" ]; then failed=$((failed + 1)); echo "FAIL harness: the run wrote into the checkout: $chg"; fi
fi
echo "service-rust-selftest: $pass ok, $failed failed"
[ "$failed" -eq 0 ]
