#!/usr/bin/env bash
# reproducible-build-check-selftest.sh -- prove scripts/reproducible-build-check.sh
# can FAIL: drives the real script on a tiny crafted module, both directions.
#   green        a plain tree builds to one hash
#   no-trimpath  the gate with -trimpath removed (the fixture embeds its source
#                path via runtime.Caller) -> two hashes -> rc 1
#   wall-clock   a -toolexec that gives the linker a different `-X main.built`
#                per build (what `-ldflags -X ...=$(date)` does) -> rc 1
#   Dockerfile   a go build line without -trimpath / CGO_ENABLED=0 -> rc 1
#   refusals     no cmd/*/main.go, two of them, a slot in the name -> rc 2
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/reproducible-build-check.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0

mk() { # mk <dir> : a one-binary module
  mkdir -p "$1/cmd/svc"
  printf 'module example.invalid/f\n\ngo 1.21\n' >"$1/go.mod"
  : >"$1/production.yaml"
  cat >"$1/cmd/svc/main.go" <<'GO'
package main

import (
	"fmt"
	"runtime"
)

var built string

func main() {
	_, file, _, _ := runtime.Caller(0)
	fmt.Println(file, built)
}
GO
}
run() { # run <name> <want-rc> <gate> <dir> [env...]
  local name=$1 want=$2 g=$3 d=$4; shift 4
  local rc=0
  ( cd "$d" && env -u PROD_UNIT_ROOT "$@" bash "$g" ) >"$tmp/$name.out" 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; tail -n 5 "$tmp/$name.out" >&2; fails=$((fails+1))
  else printf 'ok    %s\n' "$name"; fi
}

mk "$tmp/good"
run green 0 "$gate" "$tmp/good" A=1

# mutation: the gate without -trimpath
sed 's/go build -trimpath /go build /' "$gate" >"$tmp/gate-notrim.sh"
cmp -s "$gate" "$tmp/gate-notrim.sh" && { echo "FAIL  mutation did not apply (gate no longer spells 'go build -trimpath ')" >&2; fails=$((fails+1)); }
run no-trimpath 1 "$tmp/gate-notrim.sh" "$tmp/good" A=1

# mutation: a wall-clock value baked in by the linker
cat >"$tmp/stamp.sh" <<'SH'
#!/usr/bin/env bash
tool=$1; shift
if [[ "$(basename "$tool")" == link ]]; then exec "$tool" -X "main.built=$RANDOM$RANDOM$$" "$@"; fi
exec "$tool" "$@"
SH
chmod +x "$tmp/stamp.sh"
run wall-clock 1 "$gate" "$tmp/good" "REPRO_BUILD_EXTRA=-toolexec $tmp/stamp.sh"

# Dockerfile judged
mkdir -p "$tmp/df1/docker"; mk "$tmp/df1"
printf 'FROM x\nRUN go build -o /out/svc ./cmd/svc\n' >"$tmp/df1/docker/Dockerfile"
run dockerfile-bare 1 "$gate" "$tmp/df1" A=1
mkdir -p "$tmp/df2/docker"; mk "$tmp/df2"
printf 'FROM x\nRUN CGO_ENABLED=0 go build -trimpath \\\n   -o /out/svc ./cmd/svc\n' >"$tmp/df2/docker/Dockerfile"
run dockerfile-continued-ok 0 "$gate" "$tmp/df2" A=1

# refusals
mkdir -p "$tmp/none"; printf 'module x\n' >"$tmp/none/go.mod"; : >"$tmp/none/production.yaml"
run no-main 2 "$gate" "$tmp/none" A=1
mk "$tmp/two"; mkdir -p "$tmp/two/cmd/other"; cp "$tmp/two/cmd/svc/main.go" "$tmp/two/cmd/other/main.go"
run two-mains 2 "$gate" "$tmp/two" A=1
mkdir -p "$tmp/slot/cmd/<SERVICE>"; : >"$tmp/slot/production.yaml"; cp "$tmp/good/cmd/svc/main.go" "$tmp/slot/cmd/<SERVICE>/"
run slot 2 "$gate" "$tmp/slot" A=1

[[ "$fails" -eq 0 ]] || { printf 'reproducible-build-check-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "reproducible-build-check-selftest: all cases behaved"
