#!/usr/bin/env bash
# observability-provenance-selftest.sh -- the committed mutation matrix for two
# rows of verify-standard.sh that had NO selftest at all until 2026-09-21, and
# were both measured wrong in production on the same day.
#
# WHY THIS FILE EXISTS. Neither `observability:logs_correlate` nor
# `artifact-provenance` was covered by any selftest, and both were wrong:
#
#   logs_correlate     reported "19 of 32 log call sites drop the trace
#                      context" on falcon-xyz-udf-service, where NOT ONE of the
#                      19 was a log call. Its detector matched any `.Error(`
#                      with arguments, so it counted `status.Error(codes.X, …)`
#                      (the gRPC status constructor) and `http.Error(w, …)`,
#                      including one per RPC inside GENERATED
#                      Unimplemented<Service>Server stubs -- a row that gets
#                      wronger as a service's RPC surface grows.
#
#   artifact-provenance reported PASS on that same repo while its attest job was
#                      commented out in its entirety. The obvious diagnosis is
#                      wrong: the comment stripping works. The match came from
#                      live YAML -- a single `attestations: write` PERMISSIONS
#                      GRANT in a different job. The row accepted the capability
#                      as evidence of the act, which is the same defect its own
#                      comments record fixing once already for `cosign sign`.
#
# Both are the shape-without-the-property failure this framework exists to
# refuse, and both survived because nothing ever exercised the rows. A gate
# observed only green has not been observed.
#
# HOW IT TESTS. It LIFTS each row's program out of verify-standard.sh by anchor
# and runs it against fixtures, rather than restating the logic -- a selftest
# that reimplements the detector tests the reimplementation, not the thing that
# runs. That is this suite's house rule (see sbom-ordering-selftest.sh) and it
# is the reason the extraction below is anchored on distinctive lines and FAILS
# LOUDLY if an anchor stops matching, instead of silently testing nothing.
set -uo pipefail

CASES=0
FAILED=0

cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || {
  echo "observability-provenance selftest: cannot reach the repo root" >&2; exit 2; }

# Resolve the probe in either layout: `_shared/probes/…` in this framework repo
# (where it is EDITED) and `scripts/…` in an instantiated repo (where it RUNS).
PROBE="_shared/probes/verify-standard.sh"
[ -f "$PROBE" ] || PROBE="scripts/verify-standard.sh"
[ -f "$PROBE" ] || { echo "observability-provenance selftest: no verify-standard.sh found" >&2; exit 2; }

TMP=$(mktemp -d) || exit 2
trap 'rm -rf "$TMP"' EXIT

# --- extract the two programs ------------------------------------------------
# Anchors are distinctive lines, and a zero-length extraction is a hard error:
# non-vacuity-selftest.sh records six cases that silently went empty when a
# redirect was appended to the line they anchored on.
sed -n '/^  slog_plain=0$/,/^  done < <(grep -rlE/p' "$PROBE" > "$TMP/logs.sh"
[ -s "$TMP/logs.sh" ] || { echo "FAIL: logs_correlate anchor matched nothing -- the probe changed shape" >&2; exit 2; }
grep -q 'done < <(grep -rlE' "$TMP/logs.sh" || { echo "FAIL: logs_correlate extraction truncated" >&2; exit 2; }

sed -n '/^tracer_call_sites() {/,/no tracing at all/p' "$PROBE" > "$TMP/trace.sh"
[ -s "$TMP/trace.sh" ] || { echo "FAIL: tracing-wired anchor matched nothing -- the probe changed shape" >&2; exit 2; }
grep -q 'no tracing at all' "$TMP/trace.sh" || { echo "FAIL: tracing-wired extraction truncated" >&2; exit 2; }
printf 'fi\n' >> "$TMP/trace.sh"

sed -n '/^  if grep -qE "cosign\[\[:space:\]\]+attest/,/^  else row "artifact-provenance"/p' "$PROBE" > "$TMP/prov.sh"
[ -s "$TMP/prov.sh" ] || { echo "FAIL: artifact-provenance anchor matched nothing -- the probe changed shape" >&2; exit 2; }
grep -q 'else row "artifact-provenance"' "$TMP/prov.sh" || { echo "FAIL: artifact-provenance extraction truncated" >&2; exit 2; }

# --- harnesses ---------------------------------------------------------------
run_logs() {            # $1 = fixture dir -> prints "plain=<n> ctx=<n>"
  ( cd "$1" || exit 2
    # SC1090: the path is built at runtime. SC2154: both counters are assigned
    # by the fragment sourced on the line above -- lifted out of the probe
    # rather than restated here, which is the whole point of this suite.
    # The lifted fragment expands "${PROBE_GREP_EXCLUDES[@]}" unguarded; an empty array
    # is "unbound" under `set -u` on bash 3.2, so the list is non-empty here.
    # shellcheck disable=SC2034
    PROBE_GREP_EXCLUDES=(--exclude-dir=.git)
    # shellcheck disable=SC1090
    . "$TMP/logs.sh"
    # shellcheck disable=SC2154
    printf 'plain=%s ctx=%s\n' "$slog_plain" "$slog_ctx" )
}

run_trace() {           # $1 = fixture dir -> prints "<VERDICT> <first words of evidence>"
  ( cd "$1" || exit 2
    row() { printf '%s %s\n' "$2" "$(printf '%s' "$3" | awk '{print $1, $2, $3}')"; }
    declined() { return 1; }
    inbound_route_sites() { :; }
    code_lines_only() { grep -vE '^[^:]*:[0-9]+:[[:space:]]*//'; }
    # shellcheck disable=SC1090
    . "$TMP/trace.sh" )
}

run_prov() {            # $1 = workflow dir, $2 = "waived"|"" -> prints the verdict
  ( wf="$1"
    _waived="${2:-}"
    row() { printf '%s\n' "$2"; }
    waived() { [ -n "$_waived" ]; }
    # SC2034: wf_exec is not unused -- it is the INPUT the sourced fragment
    # reads, exactly as the probe builds it one line before the extracted
    # block. shellcheck cannot see across the `.` on the next line.
    # shellcheck disable=SC2034
    wf_exec="$(grep -rhE "^[^#]*" "$wf"/*.yaml 2>/dev/null | sed 's/#.*//' || true)"
    # shellcheck disable=SC1090
    . "$TMP/prov.sh" )
}

check() {               # $1 = label, $2 = expected, $3 = actual
  CASES=$((CASES+1))
  if [ "$2" = "$3" ]; then
    printf '  ok   %-58s %s\n' "$1" "$3"
  else
    printf '  FAIL %-58s expected=%s actual=%s\n' "$1" "$2" "$3"
    FAILED=$((FAILED+1))
  fi
}

# --- logs_correlate fixtures -------------------------------------------------
# HEALTHY: every real log call carries context; the only `.Error(` hits are the
# gRPC status constructor, an http.Error, and generated stubs.
mkdir -p "$TMP/logs-healthy"
cat > "$TMP/logs-healthy/server.go" <<'GO'
package server

import "log/slog"

func (s *S) A(ctx context.Context) error {
	s.logger.InfoContext(ctx, "handled")
	return status.Error(codes.InvalidArgument, "bad resolution")
}
func (s *S) B(ctx context.Context) error {
	s.logger.ErrorContext(ctx, "upstream failed")
	return status.Error(codes.Internal, "boom")
}
func (s *S) C(w http.ResponseWriter) { http.Error(w, "nope", 400) }
GO
cat > "$TMP/logs-healthy/svc_grpc.pb.go" <<'GO'
// Code generated by protoc-gen-go-grpc. DO NOT EDIT.

package v1

func (UnimplementedSvcServer) A() error { return status.Error(codes.Unimplemented, "method A not implemented") }
func (UnimplementedSvcServer) B() error { return status.Error(codes.Unimplemented, "method B not implemented") }
func (UnimplementedSvcServer) C() error { return status.Error(codes.Unimplemented, "method C not implemented") }
func (UnimplementedSvcServer) D() error { return status.Error(codes.Unimplemented, "method D not implemented") }
func (UnimplementedSvcServer) E() error { return status.Error(codes.Unimplemented, "method E not implemented") }
func (UnimplementedSvcServer) F() error { return status.Error(codes.Unimplemented, "method F not implemented") }
GO

# BROKEN: genuine plain log calls, which must still be caught.
mkdir -p "$TMP/logs-broken"
cat > "$TMP/logs-broken/server.go" <<'GO'
package server

import "log/slog"

func (s *S) A(ctx context.Context) {
	s.logger.Info("handled")
	s.logger.Warn("careful")
	s.logger.Error("bad thing", "err", err)
	s.logger.InfoContext(ctx, "ok")
}
GO

# GENERATED-ONLY: a repo whose only matches are generated must not invent a
# denominator. "0 of 0 is wrong" is the vacuous pass this framework refuses.
mkdir -p "$TMP/logs-genonly"
cp "$TMP/logs-healthy/svc_grpc.pb.go" "$TMP/logs-genonly/"

# GENERATED-LOGGER: isolates the generated-file exclusion from the receiver
# filter. In the healthy fixture above every generated hit is `status.Error`,
# so the receiver filter alone already strips them and the exclusion is
# redundant THERE -- a case that cannot fail proves nothing. Some generators do
# emit real logging, so this fixture puts a genuine `logger.Info(` inside a
# generated file: only the `DO NOT EDIT.` exclusion can keep it out of the
# count, which makes this the case that holds that half of the fix in place.
mkdir -p "$TMP/logs-genlogger"
cat > "$TMP/logs-genlogger/zz_generated_client.go" <<'GO'
// Code generated by some-codegen. DO NOT EDIT.

package client

func (c *C) Do() {
	c.logger.Info("generated client call")
	c.logger.Warn("generated retry")
}
GO
cat > "$TMP/logs-genlogger/handwritten.go" <<'GO'
package client

func (s *S) A(ctx context.Context) { s.logger.InfoContext(ctx, "ok") }
GO

# TEST-SUPPORT without the _test.go suffix (measured on falcon-xyz-ledger-service:
# 68 of 75 "plain" calls were testify require.Error in a contracttest package).
mkdir -p "$TMP/logs-testsupport/contracttest" "$TMP/logs-testsupport/testdata"
cat > "$TMP/logs-testsupport/contracttest/suite.go" <<'GO'
package contracttest

func Run(t T, s *Suite) {
	require.Error(t, err)
	assert.Error(t, err)
	s.Require().Error(err)
	s.Assert().Error(err)
	suite.Error(err)
	fake.Warn("only the package clause can exclude this")
	t.Error("x")
}
GO
# same assertion calls in a NON-test package: only the receiver filter can keep them out
cat > "$TMP/logs-testsupport/helper.go" <<'GO'
package helper

func Check(t T, b B) {
	require.Error(t, err)
	assert.Error(t, err)
	t.Error("x")
	b.Error("y")
	red.Error("a redactor, not a logger")
	red.Warn("same")
}
GO
printf 'package fixture\n\nfunc f() { logger.Info("x") }\n' > "$TMP/logs-testsupport/testdata/f.go"
cat > "$TMP/logs-testsupport/real.go" <<'GO'
package svc

func (s *S) A(ctx context.Context) {
	log.Info("a")
	logger.Warn("b")
	l.Error("c")
	slog.Debug("d")
	s.log.Info("e")
	lgr := slog.New(h)
	lgr.Info("f")
	s.logger.InfoContext(ctx, "ok")
}
GO
# a real package whose name merely ends in "test" must still be counted
mkdir -p "$TMP/logs-latest"
printf 'package latest\n\nfunc f() { logger.Info("x") }\n' > "$TMP/logs-latest/l.go"

check "logs: status.Error+http.Error+generated are NOT log calls" \
      "plain=0 ctx=2" "$(run_logs "$TMP/logs-healthy")"
check "logs: a real plain log call is still counted" \
      "plain=3 ctx=1" "$(run_logs "$TMP/logs-broken")"
check "logs: assertion receivers, *test packages and testdata are NOT log calls; real ones are" \
      "plain=6 ctx=1" "$(run_logs "$TMP/logs-testsupport")"
check "logs: package latest (ends in test, is production) is still counted" \
      "plain=1 ctx=0" "$(run_logs "$TMP/logs-latest")"
check "logs: generated-only tree yields an empty denominator" \
      "plain=0 ctx=0" "$(run_logs "$TMP/logs-genonly")"
check "logs: a real log call inside a GENERATED file is excluded" \
      "plain=0 ctx=1" "$(run_logs "$TMP/logs-genlogger")"

# PORTABILITY, checked statically because it CANNOT be checked with a fixture
# here. `grep -oc` is not portable: BSD grep (macOS) prints the number of
# MATCHES, GNU/busybox grep (ubuntu-latest, where CI runs) prints the number of
# matching LINES. Measured on two calls in one line: macOS 2, alpine 1. A
# fixture would therefore PASS on the machine this suite is usually run on and
# only fail in CI -- so the guard is a text check on the extracted program,
# which fails identically everywhere.
#
# COMMENTS ARE STRIPPED FIRST. Without that, this check fires on the comment
# in the probe that EXPLAINS the rule ("NEVER `grep -oc`") -- a guard that
# punishes documenting its own lesson, which makes the cheapest way to pass it
# deleting the explanation. Measured: it did exactly that on its first run.
oc_misuse=$(grep -vE '^[[:space:]]*#' "$TMP/logs.sh" | grep -cE "grep[[:space:]]+(-[A-Za-z]*[[:space:]]+)*-[A-Za-z]*(oc|co)[A-Za-z]*[[:space:]]" || true)
check "logs: no non-portable 'grep -oc' in the counting program" "0" "$oc_misuse"

# --- tracing-wired-in-prod fixtures ------------------------------------------
mkt() { mkdir -p "$1/cmd/svc"; printf 'module example.com/svc\n\ngo 1.21\n' > "$1/go.mod"; }
mkt "$TMP/tr-middle"
printf 'package main\n\nfunc main() {\n\tNewServer(obs.Tracer, obs.Meter)\n}\n' > "$TMP/tr-middle/cmd/svc/main.go"
mkt "$TMP/tr-discard"
printf 'package main\n\nfunc main() {\n\ttracer, err := newTracer()\n\t_ = tracer\n\t_ = err\n}\n' > "$TMP/tr-discard/cmd/svc/main.go"
mkt "$TMP/tr-lib"
cat > "$TMP/tr-lib/cmd/svc/main.go" <<'GO'
package main

import (
	"github.com/acme/shared/pkg/telemetry"
)

func main() {
	obs, err := telemetry.New(cfg)
	_, _ = obs, err
}
GO
mkt "$TMP/tr-lib-local"
cat > "$TMP/tr-lib-local/cmd/svc/main.go" <<'GO'
package main

import (
	"example.com/svc/internal/telemetry"
)

func main() {
	obs, err := telemetry.New(cfg)
	_, _ = obs, err
}
GO
# names a tracer, calls no bootstrap, passes nothing
mkt "$TMP/tr-named"
printf 'package main\n\nvar tracer = otel.Tracer("x")\n\nfunc main() {}\n' > "$TMP/tr-named/cmd/svc/main.go"

check "trace: tracer passed as a MIDDLE argument counts as wired" \
      "PASS 1 tracer call-site(s)" "$(run_trace "$TMP/tr-middle")"
check "trace: tracer declared (tracer, err :=) and discarded still FAILs" \
      "FAIL cmd/ names a" "$(run_trace "$TMP/tr-discard")"
check "trace: kept result of an EXTERNAL telemetry bootstrap passes" \
      "PASS LIBRARY-installed TracerProvider shape:" "$(run_trace "$TMP/tr-lib")"
check "trace: a telemetry package INSIDE this module is not a library install" \
      "FAIL no tracing at" "$(run_trace "$TMP/tr-lib-local")"
check "trace: a named-but-unused tracer still FAILs" \
      "FAIL cmd/ names a" "$(run_trace "$TMP/tr-named")"

# --- artifact-provenance fixtures --------------------------------------------
mkdir -p "$TMP/prov-grant" "$TMP/prov-real" "$TMP/prov-sign" "$TMP/prov-none"

# GRANT-ONLY: the exact residue a commented-out attest job leaves behind.
cat > "$TMP/prov-grant/ci.yaml" <<'YML'
jobs:
  docker-build:
    permissions:
      id-token: write
      attestations: write
    steps:
      - run: docker build .
  # attest-build:
  #   steps:
  #     - uses: actions/attest-build-provenance@v1
YML
cat > "$TMP/prov-real/ci.yaml" <<'YML'
jobs:
  attest-build:
    permissions:
      attestations: write
    steps:
      - uses: actions/attest-build-provenance@v1
YML
printf 'jobs:\n  s:\n    steps:\n      - run: cosign sign img\n' > "$TMP/prov-sign/ci.yaml"
printf 'jobs:\n  b:\n    steps:\n      - run: go build ./...\n' > "$TMP/prov-none/ci.yaml"

# A `case` inside `$( )` does not parse on bash 3.2, so the verdict classification is a function.
verdict_kind() { case "$1" in FAIL*) echo FAIL;; PASS*) echo PASS;; *) echo NA;; esac; }

grant_verdict=$(run_prov "$TMP/prov-grant")
real_verdict=$(run_prov "$TMP/prov-real")
sign_verdict=$(run_prov "$TMP/prov-sign")
none_verdict=$(run_prov "$TMP/prov-none")
waived_verdict=$(run_prov "$TMP/prov-grant" waived)

check "prov: a permissions GRANT alone does not prove provenance" \
      "FAIL" "$(verdict_kind "$grant_verdict")"
check "prov: a real attest-build-provenance step passes" \
      "PASS" "$(verdict_kind "$real_verdict")"
check "prov: signing alone still fails" \
      "FAIL" "$(verdict_kind "$sign_verdict")"
check "prov: nothing at all still fails" \
      "FAIL" "$(verdict_kind "$none_verdict")"
# The waiver must OUTRANK every diagnostic FAIL. It used to sit below them,
# which made `artifact-provenance-signing` unreachable in the one case it is
# named for -- a waiver that is dead code in its own use case.
check "prov: a granted waiver outranks the diagnostic FAILs" \
      "NA" "$waived_verdict"

# --- observability-contract-checked: EVERY manifest needs a reader -----------
# PS-2: the row used to PASS when ANY one manifest was read by a test, so a
# second manifest nobody read rode along green. Lifted from the probe by anchor.
# shellcheck disable=SC2016
sed -n '/^  obs_readers=""$/,/^  obs_pkgs=\$(/p' "$PROBE" > "$TMP/obs.sh"
[ -s "$TMP/obs.sh" ] || { echo "FAIL: observability-contract anchor matched nothing -- the probe changed shape" >&2; exit 2; }
grep -q '^  obs_pkgs=' "$TMP/obs.sh" || { echo "FAIL: observability-contract extraction truncated" >&2; exit 2; }
run_obs() {             # $1 = fixture dir, $2.. = manifests -> prints "unread=<paths>"
  ( cd "$1" || exit 2
    shift_dir=$1; shift
    : "$shift_dir"
    # SC2034: inputs read by the lifted fragment sourced below. The exclude list
    # is NON-EMPTY on purpose: an empty array is "unbound" under `set -u` on
    # bash 3.2, which is what made this selftest die on macOS /bin/bash.
    # shellcheck disable=SC2034
    PROBE_FIND_PRUNE=()
    # shellcheck disable=SC2034
    PROBE_GREP_EXCLUDES=(--exclude-dir=.git)
    # shellcheck disable=SC2034
    obs_manifests=("$@")
    # shellcheck disable=SC1090
    . "$TMP/obs.sh"
    # shellcheck disable=SC2154
    if [ "${OBS_OUT:-unread}" = why ]; then printf 'why=%s\n' "${obs_reasons%; }"
    else printf 'unread=%s\n' "$(printf '%s' "$obs_unread" | tr '\n' ' ' | sed 's/ $//')"; fi )
}
# mkfx <dir> -- a Go module with both manifests; callers add test files.
mkfx() {
  mkdir -p "$1"; printf 'module obsfix\n\ngo 1.21\n' > "$1/go.mod"
  : > "$1/spans.yaml"; : > "$1/emitted-metrics.yaml"
}
gof() {                 # gof <file> <body...>: a test file in package obsfix
  f="$1"; shift; printf 'package obsfix\n\nimport "os"\n\n%s\n' "$*" > "$f"
}
BOTH="./spans.yaml ./emitted-metrics.yaml"

mkfx "$TMP/obs-one"
gof "$TMP/obs-one/x_test.go" 'func a() { _, _ = os.ReadFile("spans.yaml") }
// emitted-metrics.yaml'
mkfx "$TMP/obs-both"
gof "$TMP/obs-both/x_test.go" 'func a() { _, _ = os.ReadFile("spans.yaml"); _, _ = os.ReadFile("emitted-metrics.yaml") }'
# shellcheck disable=SC2086
check "obs: one of two manifests unread -> the unread one is named" \
      "unread=./emitted-metrics.yaml" "$(run_obs "$TMP/obs-one" $BOTH)"
# shellcheck disable=SC2086
check "obs: both manifests read -> nothing unread" \
      "unread=" "$(run_obs "$TMP/obs-both" $BOTH)"

# (a) comment-only mention + an unrelated ReadFile must not count
mkfx "$TMP/obs-cmt"
# shellcheck disable=SC2016
gof "$TMP/obs-cmt/x_test.go" '// see "spans.yaml"
/* "observability/spans.yaml"
   and `spans.yaml` over several lines */
func a() { _, _ = os.ReadFile("other.txt") }'
check "obs: comment-only mention + unrelated ReadFile -> unread" \
      "unread=./spans.yaml" "$(run_obs "$TMP/obs-cmt" ./spans.yaml)"
# (b) the reading helper lives in ANOTHER test file of the package
mkfx "$TMP/obs-helper"
gof "$TMP/obs-helper/x_test.go" 'func a() { _ = "spans.yaml" }'
gof "$TMP/obs-helper/helper_test.go" 'func readManifest(p string) { _, _ = os.ReadFile(p) }'
check "obs: reader helper in a sibling test file -> read" \
      "unread=" "$(run_obs "$TMP/obs-helper" ./spans.yaml)"
# (c) myspans.yaml is not spans.yaml
mkfx "$TMP/obs-my"
gof "$TMP/obs-my/x_test.go" 'func a() { _, _ = os.ReadFile("myspans.yaml") }'
check "obs: myspans.yaml literal does not vouch for spans.yaml" \
      "unread=./spans.yaml" "$(run_obs "$TMP/obs-my" ./spans.yaml)"
# (d) a path literal ending in /spans.yaml
mkfx "$TMP/obs-path"
mkdir -p "$TMP/obs-path/observability"; : > "$TMP/obs-path/observability/spans.yaml"
gof "$TMP/obs-path/x_test.go" 'func a() { _, _ = os.ReadFile("../observability/spans.yaml") }'
check "obs: \"observability/spans.yaml\" literal -> read" \
      "unread=" "$(run_obs "$TMP/obs-path" ./observability/spans.yaml)"
# (e) backtick literal
mkfx "$TMP/obs-bt"
# shellcheck disable=SC2016
gof "$TMP/obs-bt/x_test.go" 'func a() { _, _ = os.ReadFile(`spans.yaml`) }'
check "obs: backtick literal -> read" \
      "unread=" "$(run_obs "$TMP/obs-bt" ./spans.yaml)"
# (f) two manifests with the same basename must not vouch for each other
mkfx "$TMP/obs-dup"
mkdir -p "$TMP/obs-dup/a" "$TMP/obs-dup/b"; : > "$TMP/obs-dup/a/spans.yaml"; : > "$TMP/obs-dup/b/spans.yaml"
printf 'package a\n' > "$TMP/obs-dup/a/a.go"; printf 'package b\n' > "$TMP/obs-dup/b/b.go"
printf 'package b\n\nimport "os"\n\nfunc t() { _, _ = os.ReadFile("b/spans.yaml") }\n' > "$TMP/obs-dup/b/b_test.go"
check "obs: same basename in two dirs -> only the one actually named is read" \
      "unread=./a/spans.yaml" "$(run_obs "$TMP/obs-dup" ./a/spans.yaml ./b/spans.yaml)"

# (g) the bare literal is AMBIGUOUS when two manifests share the basename and the
# test sits in a THIRD directory: neither manifest is vouched for, and the reason says why.
mkfx "$TMP/obs-amb"
mkdir -p "$TMP/obs-amb/internal/obsdup" "$TMP/obs-amb/third"
: > "$TMP/obs-amb/internal/obsdup/spans.yaml"
printf 'package third\n\nimport "os"\n\nfunc t() { _, _ = os.ReadFile("spans.yaml") }\n' > "$TMP/obs-amb/third/t_test.go"
check "obs: bare basename shared by two manifests, test in a third dir -> both unread" \
      "unread=./spans.yaml ./internal/obsdup/spans.yaml" "$(run_obs "$TMP/obs-amb" ./spans.yaml ./internal/obsdup/spans.yaml)"
check "obs: ambiguous bare basename -> the reason says so" \
      "why=./spans.yaml (named only by a bare basename that is ambiguous (2 manifests share it): qualify the path); ./internal/obsdup/spans.yaml (named only by a bare basename that is ambiguous (2 manifests share it): qualify the path)" \
      "$(OBS_OUT=why run_obs "$TMP/obs-amb" ./spans.yaml ./internal/obsdup/spans.yaml)"
check "obs: comment-only mention -> the reason says no literal outside comments" \
      "why=./spans.yaml (no string literal names it outside comments)" "$(OBS_OUT=why run_obs "$TMP/obs-cmt" ./spans.yaml)"
mkfx "$TMP/obs-noread"
printf 'package obsfix\n\nfunc a() { _ = "spans.yaml" }\n' > "$TMP/obs-noread/x_test.go"
check "obs: named but nothing reads a file -> the reason says so" \
      "why=./spans.yaml (named but no _test.go in that package reads a file)" "$(OBS_OUT=why run_obs "$TMP/obs-noread" ./spans.yaml)"

# (h) the //go:embed reader paths and their negative twins
mkfx "$TMP/obs-embed"
printf 'package obsfix\n\nimport _ "embed"\n\n//go:embed spans.yaml\nvar spansRaw string\n\nfunc a() { _ = "spans.yaml"; _ = spansRaw }\n' > "$TMP/obs-embed/x_test.go"
check "obs: //go:embed directive is the only reader -> read" \
      "unread=" "$(run_obs "$TMP/obs-embed" ./spans.yaml)"
mkfx "$TMP/obs-embedfs"
printf 'package obsfix\n\nimport "embed"\n\n//go:embed spans.yaml\nvar fsys embed.FS\n\nfunc a() { _, _ = fsys.ReadFile("spans.yaml") }\n' > "$TMP/obs-embedfs/x_test.go"
check "obs: //go:embed + embed.FS -> read" \
      "unread=" "$(run_obs "$TMP/obs-embedfs" ./spans.yaml)"
mkfx "$TMP/obs-noreader"
printf 'package obsfix\n\nfunc a() { _ = "spans.yaml" }\n' > "$TMP/obs-noreader/x_test.go"
check "obs: manifest named, no reader at all -> unread" \
      "unread=./spans.yaml" "$(run_obs "$TMP/obs-noreader" ./spans.yaml)"
mkfx "$TMP/obs-embedcmt"
printf 'package obsfix\n\n// see //go:embed spans.yaml\nfunc a() { _ = "spans.yaml" }\n' > "$TMP/obs-embedcmt/x_test.go"
check "obs: //go:embed only inside a comment -> unread" \
      "unread=./spans.yaml" "$(run_obs "$TMP/obs-embedcmt" ./spans.yaml)"

# --- mutation cases ------------------------------------------------------------
# One planted change per lifted program: the extracted fragment (the gate that really runs) is mutated in place,
# the key fixture is run through the SAME harness, and the case is RED when its answer differs from the real
# gate's. An anchor not found exactly once FAILS loudly; the original fragment is restored after each run.
mut_lifted() { # name file anchor-old new harness fixture arg want : the mutant must print EXACTLY the degraded string <want> (never empty, never a crash), and that must differ from the real gate's answer
  local name="$1" file="$2" old="$3" new="$4" harness="$5" fx="$6" arg="${7:-}" want="${8:?mut_lifted: the exact degraded string is required}" real mut
  CASES=$((CASES+1))
  real=$($harness "$fx" $arg)
  cp "$file" "$file.orig"
  if ! OLD="$old" NEW="$new" SRC="$file" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["SRC"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$file" "$file.orig"; then
    cp "$file.orig" "$file"; rm -f "$file.orig"
    printf '  FAIL mutation %s: anchor not found exactly once\n' "$name"; FAILED=$((FAILED+1)); return
  fi
  # a mutant that does not even parse can print the degraded counts by crashing (a crashed counter reads 0): refuse it
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$file" 2>/dev/null; then
    cp "$file.orig" "$file"; rm -f "$file.orig"
    printf '  FAIL mutation %s: the mutated fragment is not valid bash (a crash is not a catch)\n' "$name"; FAILED=$((FAILED+1)); return
  fi
  mut=$($harness "$fx" $arg)
  cp "$file.orig" "$file"; rm -f "$file.orig"
  if [ -n "$real" ] && [ -n "$mut" ] && [ "$real" != "$mut" ] && [ "$mut" = "$want" ]; then printf 'MUTATION-RED: %s (%s -> %s)\n' "$name" "$real" "$mut"
  else printf '  FAIL mutation %s not RED (real=%s mutant=%s wanted=%s)\n' "$name" "$real" "${mut:-<empty>}" "$want"; FAILED=$((FAILED+1)); fi
}
# 1. a permissions GRANT accepted as the attestation itself -> the grant-only fixture stops failing
mut_lifted prov-grant-as-evidence "$TMP/prov.sh" 'cosign[[:space:]]+attest|--provenance=true' 'cosign[[:space:]]+attest|attestations:[[:space:]]*write|--provenance=true' run_prov "$TMP/prov-grant" "" "PASS"
# 2. the generated-file exclusion dropped -> the logger call inside a generated file is counted
mut_lifted logs-generated-counted "$TMP/logs.sh" '[[ "$_loghdr" == *"Code generated"*"DO NOT EDIT."* ]] && continue' ':' run_logs "$TMP/logs-genlogger" "" "plain=2 ctx=1"
# 3. the real-word carve-out dropped -> package latest (production, ends in test) is wrongly skipped as test support
mut_lifted logs-latest-skipped "$TMP/logs.sh" 'latest|attest|contest|protest) ;;' 'attest|contest|protest) ;;' run_logs "$TMP/logs-latest" "" "plain=0 ctx=0"
# 4. the Context-call count dropped -> a repo whose calls all carry ctx reads as having none
mut_lifted logs-ctx-uncounted "$TMP/logs.sh" "grep -oE '\\.(Info|Warn|Error|Debug)Context\\(' | wc -l" "grep -oE 'NOSUCHCTX' | wc -l" run_logs "$TMP/logs-healthy" "" "plain=0 ctx=0"

# --- verdict -----------------------------------------------------------------
if [ "$CASES" -eq 0 ]; then
  echo "observability-provenance selftest: ZERO cases ran -- refusing to report a pass over an empty set" >&2
  exit 2
fi
if [ "$FAILED" -ne 0 ]; then
  echo "observability-provenance selftest: $FAILED of $CASES case(s) FAILED" >&2
  exit 1
fi
echo "observability-provenance selftest: $CASES cases passed"
