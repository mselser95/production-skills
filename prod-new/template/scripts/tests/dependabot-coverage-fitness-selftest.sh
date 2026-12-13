#!/usr/bin/env bash
# dependabot-coverage-fitness-selftest.sh -- prove scripts/dependabot-coverage-fitness.sh
# can FAIL: drives the real script against crafted trees, both directions.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/dependabot-coverage-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0

# case <name> <want rc> <setup function>; each case gets a fresh tree with a workflow and a go.mod.
case_() {
  local name=$1 want=$2 setup=$3 d="$tmp/$1"
  mkdir -p "$d/.github/workflows"
  : > "$d/.github/workflows/ci.yaml"; : > "$d/go.mod"
  "$setup" "$d"
  local rc=0
  bash "$gate" "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1))
  else printf 'ok    %s\n' "$name"; fi
}
entry() { printf '  - package-ecosystem: %s\n    directory: %s\n    schedule:\n      interval: weekly\n' "$1" "$2"; }
cfg() { { printf 'version: 2\nupdates:\n'; cat; } > "$1/.github/dependabot.yml"; }

full()      { { entry gomod /; entry github-actions /; } | cfg "$1"; }
nogomod()   { { entry github-actions /; } | cfg "$1"; }
noactions() { { entry gomod /; } | cfg "$1"; }
nocfg()     { :; }
newdocker() { full "$1"; mkdir -p "$1/svc"; : > "$1/svc/Dockerfile"; }
dockerok()  { full "$1"; entry docker /svc >> "$1/.github/dependabot.yml"; mkdir -p "$1/svc"; : > "$1/svc/Dockerfile"; }
dockerdirs(){ full "$1"; printf '  - package-ecosystem: docker\n    directories:\n      - "/a"\n      - "/b"\n    schedule:\n      interval: weekly\n' >> "$1/.github/dependabot.yml"; mkdir -p "$1/a" "$1/b"; : > "$1/a/Dockerfile"; : > "$1/b/x.Dockerfile"; }
dockerdirs_missing() { dockerdirs "$1"; mkdir -p "$1/c"; : > "$1/c/Dockerfile.dev"; }
npmroot_red() { full "$1"; mkdir -p "$1/web"; : > "$1/web/package.json"; }
npmglob_ok() { full "$1"; entry npm '"/*"' >> "$1/.github/dependabot.yml"; mkdir -p "$1/web"; : > "$1/web/package.json"; }
wrongeco()  { { entry gomod /; entry github-actions /; entry npm /svc; } | cfg "$1"; mkdir -p "$1/svc"; : > "$1/svc/Dockerfile"; }
ignored_ok(){ full "$1"; mkdir -p "$1/web/node_modules/x" "$1/pkg/testdata"; : > "$1/web/node_modules/x/package.json"; : > "$1/pkg/testdata/go.mod"; }
commented() { { entry gomod /; entry github-actions /; printf '#  - package-ecosystem: docker\n#    directory: /svc\n'; } | cfg "$1"; mkdir -p "$1/svc"; : > "$1/svc/Dockerfile"; }

case_ full-ok            0 full
case_ docker-entry-ok    0 dockerok
case_ docker-directories 0 dockerdirs
case_ npm-glob-ok        0 npmglob_ok
case_ ignored-dirs-ok    0 ignored_ok
case_ gomod-dropped-red  1 nogomod
case_ actions-dropped-red 1 noactions
case_ no-config-red      1 nocfg
case_ new-docker-dir-red 1 newdocker
case_ directories-miss-red 1 dockerdirs_missing
case_ npm-no-entry-red   1 npmroot_red
case_ wrong-eco-red      1 wrongeco
case_ commented-out-red  1 commented

mkdir -p "$tmp/empty"
if bash "$gate" "$tmp/empty" >/dev/null 2>&1; then printf 'FAIL  nothing-detected green\n' >&2; fails=$((fails+1)); else printf 'ok    nothing-detected red\n'; fi

[[ "$fails" -eq 0 ]] || { printf 'dependabot-coverage-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "dependabot-coverage-fitness-selftest: all cases behaved"
