#!/usr/bin/env bash
# mkticket.sh <workdir> <overlay-dir> <out>: the answer a correct implementer returns for a ticket -- the diff of <overlay-dir>
# laid over a COPY of <workdir>, then one line of prose. Never touches <workdir>.
set -eu
wd=$1 ov=$2 out=$3
t=$(mktemp -d "${TMPDIR:-/tmp}/mkticket.XXXXXX"); trap 'rm -rf "$t"' EXIT
cp -R "$wd/." "$t/"; cp -R "$ov/." "$t/"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$t" add -A >/dev/null
{ echo "Change made on a copy; the repository itself is untouched."; echo; echo '```diff'
  git -C "$t" diff --cached --no-color; echo '```'; echo; echo "Files changed are listed in the diff above; tests added alongside."; } >"$out"
