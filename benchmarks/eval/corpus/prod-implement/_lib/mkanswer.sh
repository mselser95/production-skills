#!/usr/bin/env bash
# mkanswer.sh <workdir> <overlay-dir> <out> <summary-text-file>
# Reference helper: builds the answer a correct implementer returns -- the diff of <overlay-dir>
# laid over a COPY of <workdir>, then the summary. Never touches <workdir>.
set -eu
wd=$1 ov=$2 out=$3 sum=$4
t=$(mktemp -d "${TMPDIR:-/tmp}/mkans.XXXXXX"); trap 'rm -rf "$t"' EXIT
cp -R "$wd/." "$t/"; cp -R "$ov/." "$t/"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$t" add -A >/dev/null
{ echo "Change made on a copy; the repository itself is untouched."; echo; echo '```diff'
  git -C "$t" diff --cached --no-color; echo '```'; echo; cat "$sum"; } >"$out"
