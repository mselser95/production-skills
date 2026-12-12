#!/usr/bin/env bash
# select-example.sh <events|crud> <dest>
#
# Assembles the prod-new scaffold with the chosen example domain.
#   events: a plain copy of template/ (the event-sourced ledger example).
#   crud:   template/ minus the event-sourced removal set below, overlaid with
#           template-crud/ (its README is not copied), plus pgx v5.13.0 in the
#           result's go.mod/go.sum.
# The removal set is DATA: every entry must match at least one path in the
# fresh copy, else the script FAILs, so the list cannot rot silently when the
# template moves. Needs network for `go get` (crud only). bash 3.2-safe.
set -eu

PGX_VERSION="v5.13.0"

# Paths relative to the copied template root; shell globs allowed, no spaces.
REMOVAL_SET='
internal/platform/eventlog
internal/platform/outboxlog
internal/platform/relay
internal/adapter/out/store
internal/domain/ledger*
internal/app/ledger*
internal/domain/replay_corpus_test.go
regressions/2026-08-17-duplicate-deposit-and-overdraft-guard
cmd/<SERVICE>/recovery_test.go
cmd/<SERVICE>/rebuild_test.go
cmd/<SERVICE>/compaction_test.go
cmd/<SERVICE>/reconcile_test.go
cmd/<SERVICE>/propagation_test.go
internal/e2e/svc_integration_test.go
internal/app/effect_identity.go
internal/app/invariants.go
internal/app/tracing_contract_test.go
internal/app/conformance_kit_test.go
internal/domain/money_bench_test.go
verification/ratified/invariants_test.go
.prod/ratify-queue/001-units-conserved.yaml
.prod/ratify-queue/002-duplicate-event-single-effect.yaml
verification/simulation/sim_test.go
'

die() { echo "select-example: FAIL: $*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: select-example.sh <events|crud> <dest>"
kind=$1
dest=$2
case "$kind" in events | crud) ;; *) die "kind must be events or crud, got '$kind'" ;; esac

here=$(cd "$(dirname "$0")" && pwd)
tpl="$here/../template"
overlay="$here/../template-crud"
[ -d "$tpl" ] || die "missing $tpl"

if [ -e "$dest" ] && [ -n "$(command ls -A "$dest" 2>/dev/null)" ]; then
  die "dest '$dest' exists and is not empty"
fi
mkdir -p "$dest"
dest=$(cd "$dest" && pwd)

cp -R "$tpl/." "$dest/"

if [ "$kind" = events ]; then
  echo "select-example: events -> $dest"
  exit 0
fi

[ -d "$overlay" ] || die "missing $overlay"

cd "$dest"
for pat in $REMOVAL_SET; do
  matched=0
  # shellcheck disable=SC2231 # glob expansion of the data entry is the point
  for p in $pat; do
    if [ -e "$p" ]; then
      matched=1
      rm -rf "$p"
    fi
  done
  [ "$matched" = 1 ] || die "removal-set entry matches nothing: $pat"
done

# Overlay everything but its own README (the template's root README stays).
(cd "$overlay" && tar -cf - --exclude='./README.md' .) | tar -xf -

command -v go >/dev/null 2>&1 || die "go not on PATH (needed to add pgx)"
# The tree still holds the <OWNER>/<SERVICE> placeholders, which are not a
# valid module path, so go cannot run on it as is. Swap them for a throwaway
# path, resolve the dependency, and swap back; go.mod/go.sum keep only the
# pgx pin and what it pulls in.
ph='github.com/<OWNER>/<SERVICE>'
tmp='example.invalid/svc'
swap() { # swap <from> <to>: rewrite every text file that mentions <from>
  grep -rlF --include='*.go' --include=go.mod -e "$1" . | while IFS= read -r f; do
    sed "s#$1#$2#g" "$f" >"$f.sel" && mv "$f.sel" "$f"
  done
}
# `cmd/<SERVICE>` is not a valid import path either: park it under a legal name.
mv 'cmd/<SERVICE>' cmd/svc-tmp
swap "$ph" "$tmp"
go get "github.com/jackc/pgx/v5@$PGX_VERSION" >/dev/null 2>&1 || { swap "$tmp" "$ph"; mv cmd/svc-tmp 'cmd/<SERVICE>'; die "go get pgx $PGX_VERSION failed"; }
go mod tidy >"$dest/.tidy.log" 2>&1 || { tail -n 15 "$dest/.tidy.log" >&2; swap "$tmp" "$ph"; mv cmd/svc-tmp 'cmd/<SERVICE>'; die "go mod tidy failed"; }
rm -f .tidy.log
swap "$tmp" "$ph"
mv cmd/svc-tmp 'cmd/<SERVICE>'
grep -q "github.com/jackc/pgx/v5 $PGX_VERSION" go.mod || die "go.mod does not pin pgx $PGX_VERSION"

echo "select-example: crud -> $dest"
