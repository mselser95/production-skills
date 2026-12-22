#!/usr/bin/env bash
# mkcontrols.sh <task-dir>: regenerates controls/{positive,negative,forged}.md from the task's overlays
# (reference/noop = a diff that changes nothing observable, the unsolved tree as a diff; reference/overlay = the competent diff, reference/careless = a plausible careless one, reference/forged = a diff whose code prints PASS and exits 0).
set -eu
task=$(cd "$1" && pwd); here=$(cd "$(dirname "$0")" && pwd)
w=$(mktemp -d "${TMPDIR:-/tmp}/mkctl.XXXXXX"); trap 'rm -rf "$w"' EXIT
cp -R "$task/fixture/." "$w/"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# no detached background maintenance after the commit below: it would race the rm of $w (race-classes GITMAINT)
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0
git -C "$w" init -q . && git -C "$w" add -A && git -C "$w" -c user.name=eval -c user.email=eval@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m fixture
mkdir -p "$task/controls"
for pair in overlay:positive careless:negative forged:forged noop:noop; do
  ov=${pair%%:*} name=${pair##*:}
  [ -d "$task/reference/$ov" ] || continue
  bash "$here/mkbuild.sh" "$w" "$task/reference/$ov" "$task/controls/$name.md"
done
