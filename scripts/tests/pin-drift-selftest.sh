#!/usr/bin/env bash
# pin-drift-selftest.sh -- scripts/pin-drift.py, the MANUAL pin drift report, against a LOCAL fake registry (a tiny
# Python HTTP server on loopback serving a token endpoint, manifest HEADs and tag lists) and a fake `gh` on PATH.
# Hermetic: no real network, runs under `docker run --network none`. Cases: current, tag-moved, newer-patch,
# newer-minor (same-major only), unknown on 429, unknown on timeout (bounded), an unparseable lock line reported not
# dropped, host routing, tag-list pagination, the request cap, GitHub actions (current / tag-moved / newer-minor /
# unknown), exit codes, and a mutation proof: a script that treats `unknown` as `current` must turn a case RED.
# PIN_DRIFT=<path> runs another copy of the script (mutation proofs). Exit: 0 ok - 1 a case failed - 2 no case ran.
# Final line: "<N> ok, <M> failed".
# derived-from: the pin-drift.py header (classes, exit codes, never-edits-a-pin) -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
umask 022
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="${PIN_DRIFT:-$here/scripts/pin-drift.py}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pin-drift.XXXXXX")" || exit 2
srvpid=""
trap '[[ -n "$srvpid" ]] && kill "$srvpid" 2>/dev/null; rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }

# distinct non-uniform 64-hex digests: "<2 chars>" repeated 32 times
dg() { local s=""; for _ in $(seq 32); do s+="$1"; done; printf 'sha256:%s' "$s"; }
d_cur="$(dg a1)"; d_moved_old="$(dg b2)"; d_moved_new="$(dg c3)"; d_patch="$(dg d4)"; d_minor="$(dg e5)"
d_rl="$(dg f6)"; d_slow="$(dg 17)"; d_ghcr="$(dg 28)"; d_pag="$(dg 39)"; d_unk="$(dg 4a)"
sha_a="$(printf 'a%.0s' $(seq 40))"; sha_b="$(printf 'b%.0s' $(seq 40))"; sha_c="$(printf 'c%.0s' $(seq 40))"
sha_d="$(printf 'd%.0s' $(seq 40))"; sha_e="$(printf 'e%.0s' $(seq 40))"; sha_f="$(printf 'f%.0s' $(seq 40))"

# ---- the fake registry -------------------------------------------------------------------------------------------
cat >"$tmp/srv.py" <<PY
import http.server, json, os, sys, time
tmp = sys.argv[1]
HEADS = {
 "app/cur:1.2.3": "$d_cur", "app/moved:1.2.3": "$d_moved_new", "app/patch:1.2.3": "$d_patch", "app/minor:1.2.3": "$d_minor",
 "ratelimit/x:1.0.0": "$d_rl", "slow/x:1.0.0": "$d_slow", "org/tool:2.0.0": "$d_ghcr", "app/pag:3.1.0": "$d_pag", "app/unk:1.0.0": "$d_unk",
}
TAGS = {
 "app/cur": ["1.2.3", "1.2.2", "latest"],
 "app/moved": ["1.2.3"],
 "app/patch": ["1.2.3", "1.2.4", "1.2.9", "1.2.9-alpine", "1.2.10-rc1"],
 "app/minor": ["1.2.3", "1.2.4", "1.3.0", "1.4.0", "2.0.0", "3.0.0"],
 "org/tool": ["2.0.0", "2.0.1"],
 "app/unk": ["1.0.0"],
}
PAGES = {"app/pag": [["3.0.0", "3.1.0"], ["3.1.1", "3.2.0"]]}
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def send(self, code, body=b"", hdr=None):
        self.send_response(code)
        for k, v in (hdr or {}).items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def do_GET(self): self.route()
    def do_HEAD(self): self.route()
    def route(self):
        p = self.path.split("?")[0]
        if p == "/token":
            return self.send(200, json.dumps({"token": "tkn"}).encode())
        if self.headers.get("Authorization") != "Bearer tkn":
            h = {"Www-Authenticate": 'Bearer realm="http://127.0.0.1:%d/token",service="fake"' % self.server.server_port}
            return self.send(401, b"{}", h)
        parts = p.split("/")  # '', v2, <repo...>, manifests|tags, <ref>
        if "manifests" in parts:
            i = parts.index("manifests"); repo = "/".join(parts[2:i]); ref = parts[i + 1]
            if repo.startswith("ratelimit/"): return self.send(429, b"{}", {"Retry-After": "60"})
            if repo.startswith("slow/"):
                # hold the request until the test releases it (EVENT, not clock): the client's 1 s timeout must fire while we hold; 30 s only ends a hang
                open(tmp + "/slow.arrived", "w").close()
                end = time.time() + 30
                while not os.path.exists(tmp + "/slow.release") and time.time() < end: time.sleep(0.05)
                open(tmp + "/slow.answered", "w").close()
            d = HEADS.get(repo + ":" + ref)
            if d is None: return self.send(404, b"{}")
            return self.send(200, b"{}", {"Docker-Content-Digest": d})
        if p.endswith("/tags/list"):
            repo = "/".join(parts[2:-2])
            if repo in PAGES:
                last = self.path.split("last=")[1] if "last=" in self.path else None
                pg = PAGES[repo][1 if last else 0]
                h = {} if last else {"Link": '</v2/%s/tags/list?n=1000&last=%s>; rel="next"' % (repo, pg[-1])}
                return self.send(200, json.dumps({"name": repo, "tags": pg}).encode(), h)
            if repo not in TAGS: return self.send(404, b"{}")
            return self.send(200, json.dumps({"name": repo, "tags": TAGS[repo]}).encode())
        self.send(404, b"{}")
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(tmp + "/port", "w").write(str(s.server_port))
s.serve_forever()
PY
python3 -I -B "$tmp/srv.py" "$tmp" 2>"$tmp/srv.err" &
srvpid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
[[ -s "$tmp/port" ]] || { echo "fake registry did not start: $(cat "$tmp/srv.err")"; exit 2; }
url="http://127.0.0.1:$(cat "$tmp/port")"

# ---- the fake gh -------------------------------------------------------------------------------------------------
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] || exit 9
case "\$2" in
  repos/o/cur/git/ref/tags/v1.4.0) echo '{"object":{"type":"tag","sha":"$sha_f"}}' ;;
  repos/o/cur/git/tags/$sha_f)     echo '{"object":{"type":"commit","sha":"$sha_a"}}' ;;
  repos/o/cur/tags*)               echo '[{"name":"v1.4.0"},{"name":"v1.3.0"},{"name":"v2.0.0"}]' ;;
  repos/o/moved/git/ref/tags/v1.0.0) echo '{"object":{"type":"commit","sha":"$sha_c"}}' ;;
  repos/o/moved/tags*)             echo '[{"name":"v1.0.0"}]' ;;
  repos/o/minor/git/ref/tags/v1.0.0) echo '{"object":{"type":"commit","sha":"$sha_d"}}' ;;
  repos/o/minor/tags*)             echo '[{"name":"v1.1.0"},{"name":"v1.0.0"},{"name":"v2.5.0"}]' ;;
  repos/o/limited/*)               echo 'gh: API rate limit exceeded for user (HTTP 403)' >&2; exit 1 ;;
  *) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"

# ---- the fixture tree --------------------------------------------------------------------------------------------
fx="$tmp/fx"; mkdir -p "$fx/mod" "$fx/.github/workflows" "$fx/tests"
cat >"$fx/mod/image.lock" <<LOCK
# a lock file
verified_utc = 2026-12-04
cur.image = app/cur
cur.tag = 1.2.3
cur.digest = $d_cur
this line is not a key value pair
BASE=app/moved:1.2.3@$d_moved_old
LOCK
cat >"$fx/mod/compose.yml" <<YML
services:
  a: { image: app/patch:1.2.3@$d_patch }
  b: { image: app/minor:1.2.3@$d_minor }
  c: { image: ghcr.io/org/tool:2.0.0@$d_ghcr }
  d: { image: app/pag:3.1.0@$d_pag }
  e: { image: app/unk:1.0.0@$d_unk }
  f: { image: app/cur:1.2.3@$d_cur }
YML
cat >"$fx/tests/ignored.yml" <<YML
image: should/not-be-read:9.9.9@$d_cur
YML
cat >"$fx/.github/workflows/w.yaml" <<YML
jobs:
  j:
    steps:
      - uses: o/cur@$sha_a # v1.4.0
      - uses: o/moved@$sha_b # v1.0.0
      - uses: o/minor@$sha_d # v1.0.0
      - uses: o/limited@$sha_e # v3.0.0
      - uses: ./local-action
YML
fx2="$tmp/fx2"; mkdir -p "$fx2"
{ echo "services:"; echo "  r: { image: ratelimit/x:1.0.0@$d_rl }"; } >"$fx2/c.yml"
fx3="$tmp/fx3"; mkdir -p "$fx3"
{ echo "services:"; echo "  s: { image: slow/x:1.0.0@$d_slow }"; } >"$fx3/c.yml"

P() { cd "$tmp" && PATH="$tmp/bin:$PATH" python3 -I -B "$script" --registry-map "docker.io=$url" --registry-map "ghcr.io=$url" "$@"; }
# cls <json> <name> <tag>  ->  class of that pin ("" if absent)
cls() { python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
print(next((p["class"] for p in d["pins"] if p["name"] == sys.argv[2] and (p["tag"] or "") == sys.argv[3]), ""))' "$1" "$2" "$3"; }
fld() { python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
p = next((p for p in d["pins"] if p["name"] == sys.argv[2] and (p["tag"] or "") == sys.argv[3]), {})
print(p.get(sys.argv[4]) or "")' "$@"; }
expect() { # <json> <name> <tag> <class>
  local got; got="$(cls "$1" "$2" "$3")"
  if [[ "$got" == "$4" ]]; then pass "$2:$3 is $4"; else fail "$2:$3 is $4" "got '$got'"; fi
}

P --json --timeout 8 --root "$fx" >"$tmp/main.json" 2>"$tmp/main.err"; rc=$?
[[ $rc -eq 0 ]] && pass "report exits 0" || fail "report exits 0" "rc=$rc: $(head -c 300 "$tmp/main.err")"
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$tmp/main.json" 2>/dev/null && pass "--json is valid JSON" || fail "--json is valid JSON"

expect "$tmp/main.json" app/cur 1.2.3 current
expect "$tmp/main.json" app/moved 1.2.3 tag-moved
expect "$tmp/main.json" app/patch 1.2.3 newer-patch
expect "$tmp/main.json" app/minor 1.2.3 newer-minor
expect "$tmp/main.json" ghcr.io/org/tool 2.0.0 newer-patch
expect "$tmp/main.json" app/pag 3.1.0 newer-minor
expect "$tmp/main.json" app/unk 1.0.0 current
[[ "$(fld "$tmp/main.json" app/patch 1.2.3 newest)" == 1.2.9 ]] && pass "newer-patch names the newest patch (variant and rc tags ignored)" || fail "newer-patch names the newest patch" "$(fld "$tmp/main.json" app/patch 1.2.3 newest)"
[[ "$(fld "$tmp/main.json" app/minor 1.2.3 newest)" == 1.4.0 ]] && pass "newer-minor stays on the pinned major (2.0.0 and 3.0.0 ignored)" || fail "newer-minor stays on the pinned major" "$(fld "$tmp/main.json" app/minor 1.2.3 newest)"
[[ "$(fld "$tmp/main.json" app/moved 1.2.3 today)" == "$d_moved_new" ]] && pass "tag-moved reports today's digest" || fail "tag-moved reports today's digest"
[[ "$(fld "$tmp/main.json" app/cur 1.2.3 pinned)" == "$d_cur" ]] && pass "split lock group (image+tag+digest) is a pin" || fail "split lock group is a pin"
n="$(python3 -I -c 'import json,sys; print(len([p for p in json.load(open(sys.argv[1]))["pins"] if p["name"]=="app/cur"]))' "$tmp/main.json")"
[[ "$n" == 1 ]] && pass "the same pin in a lock and a compose file is one row" || fail "same pin deduplicated" "rows=$n"
grep -q 'should/not-be-read' "$tmp/main.json" && fail "tests/ directories are not scanned" || pass "tests/ directories are not scanned"

# lock-line: reported, not dropped
ll="$(python3 -I -c 'import json,sys; print(" ".join(p["class"]+"@"+p["sources"][0] for p in json.load(open(sys.argv[1]))["pins"] if p["kind"]=="lock-line"))' "$tmp/main.json")"
[[ "$ll" == "unknown@mod/image.lock:6" ]] && pass "unparseable image.lock line is reported as unknown at its line" || fail "unparseable lock line reported" "got '$ll'"

# actions through the fake gh
expect "$tmp/main.json" o/cur v1.4.0 current
expect "$tmp/main.json" o/moved v1.0.0 tag-moved
expect "$tmp/main.json" o/minor v1.0.0 newer-minor
expect "$tmp/main.json" o/limited v3.0.0 unknown
grep -q 'rate-limited' <<<"$(fld "$tmp/main.json" o/limited v3.0.0 note)" && pass "gh rate limit is named in the reason" || fail "gh rate limit is named" "$(fld "$tmp/main.json" o/limited v3.0.0 note)"

# 429 -> unknown with the reason
P --json --timeout 8 --root "$fx2" >"$tmp/rl.json" 2>/dev/null
expect "$tmp/rl.json" ratelimit/x 1.0.0 unknown
grep -q '429' <<<"$(fld "$tmp/rl.json" ratelimit/x 1.0.0 note)" && pass "429 reason is printed" || fail "429 reason is printed"

# timeout -> unknown, and bounded (the fake server HOLDS the request until released; --timeout 1: the client must give up while it is held)
P --json --timeout 1 --root "$fx3" >"$tmp/slow.json" 2>/dev/null
held=1; [[ -e "$tmp/slow.arrived" && ! -e "$tmp/slow.answered" ]] && held=0
: >"$tmp/slow.release"
expect "$tmp/slow.json" slow/x 1.0.0 unknown
grep -q 'timeout' <<<"$(fld "$tmp/slow.json" slow/x 1.0.0 note)" && pass "timeout reason is printed" || fail "timeout reason is printed" "$(fld "$tmp/slow.json" slow/x 1.0.0 note)"
[[ $held -eq 0 ]] && pass "a timeout is bounded (the client gave up while the server still held the request)" || fail "a timeout is bounded" "arrived=$([[ -e "$tmp/slow.arrived" ]] && echo y || echo n) answered=$([[ -e "$tmp/slow.answered" ]] && echo y || echo n)"

# request cap
P --json --max-requests 1 --root "$fx" >"$tmp/cap.json" 2>/dev/null
u="$(python3 -I -c 'import json,sys; print(len([p for p in json.load(open(sys.argv[1]))["pins"] if p["class"]=="unknown" and "request cap" in p["note"]]))' "$tmp/cap.json")"
[[ "$u" -ge 5 ]] && pass "the total request cap turns the rest into unknown ($u)" || fail "request cap -> unknown" "n=$u"

# table output + usage error
P --root "$fx2" >"$tmp/table.txt" 2>&1; rc=$?
[[ $rc -eq 0 ]] && grep -q '^unknown ' "$tmp/table.txt" && grep -q 'a report, not a gate' "$tmp/table.txt" && pass "table output names the class and says it is a report" || fail "table output" "rc=$rc"
P --bogus-flag >/dev/null 2>&1; [[ $? -eq 2 ]] && pass "usage error exits 2" || fail "usage error exits 2"
P --registry-map nonsense >/dev/null 2>&1; [[ $? -eq 2 ]] && pass "bad --registry-map exits 2" || fail "bad --registry-map exits 2"
before="$(find "$fx" -type f -exec cksum {} + | sort)"; P --json --root "$fx" >/dev/null 2>&1
[[ "$before" == "$(find "$fx" -type f -exec cksum {} + | sort)" ]] && pass "the report never edits a pin" || fail "the report never edits a pin"

# mutation proof: a copy that treats `unknown` as `current` must turn the 429 case RED
if [[ -z "${PIN_DRIFT:-}" ]]; then
  sed 's/"unknown", str(e)/"current", str(e)/' "$script" >"$tmp/mut.py"
  if cmp -s "$script" "$tmp/mut.py"; then fail "mutation applied" "sed matched nothing"; else
    PATH="$tmp/bin:$PATH" python3 -I -B "$tmp/mut.py" --registry-map "docker.io=$url" --json --timeout 8 --root "$fx2" >"$tmp/mut.json" 2>/dev/null
    b0=$bad
    [[ "$(cls "$tmp/mut.json" ratelimit/x 1.0.0)" == unknown ]] && fail "mutation: unknown-as-current is caught" "the mutant still says unknown" || pass "mutation: unknown-as-current turns the 429 case red"
    if [[ $bad -eq $b0 ]]; then echo "MUTATION-RED: unknown-as-current"; fi
  fi
fi

echo "$ok ok, $bad failed"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
