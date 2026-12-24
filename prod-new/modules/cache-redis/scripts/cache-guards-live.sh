#!/usr/bin/env bash
# shellcheck disable=SC1083  # the braces in keys like app:v1:t:{a1} are literal hash tags, not shell expansions
# cache-guards-live.sh - LIVE proof of the guarded operations on the real pinned server (Docker
# needed; NOT hermetic, NOT part of the selftest). A shorter lane than cache-live.sh: only the
# cache, the `functions` loader and the proofs the cache-patterns contracts rely on.
#   1. the library is loaded by the `loader` user; the loader can load and list, nothing else
#   2. the app user CANNOT: EVAL / EVALSHA / EVAL_RO, SCRIPT, FUNCTION load/delete/flush/list,
#      FCALL_RO, an FCALL of a function it was not granted, CONFIG, KEYS, SCAN, FLUSHALL, a key
#      outside app:* (also from inside a function). A control grants +eval at runtime: it then works.
#   3. cache-aside stale-set race: reader's late fill is REFUSED after the writer's delete
#      (controls: with no writer the fill lands; an unguarded SET leaves the stale value)
#   4. lease token: a late setter with an expired / voided / wrong token is refused
#   5. version guard: older never replaces newer (also past 2^53, "9" vs "10"), tombstones, TTLs
#   6. 2000 concurrent puts from 4 clients end at the maximum version (control: unguarded HSET does not)
#   7. the library is restored by the sidecar after FUNCTION DELETE and after a server restart
# Key naming: the value, its lease and its lock share ONE hash tag ({a1}), so `UNLINK value lease` is a single-slot command on a cluster too (cluster itself is not run here).
# Containers/networks/volumes carry the project name mcg<pid>; only those are removed. Exit 0 = all green.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
U="$ROOT/redis"
P="mcg$$"
CT="$P-valkey-1"
FN="$P-functions-1"
S="$(mktemp -d "${TMPDIR:-/tmp}/cache-guards.XXXXXX")"
fail=0; pass=0
ok()  { pass=$((pass+1)); echo "PASS  [${SECONDS}s] $*"; }
bad() { fail=$((fail+1)); echo "FAIL  $*"; }
lockv() { grep -E "^$2 *=" "$1" | head -1 | sed 's/^[^=]*= *//'; }
DC() { (cd "$S/redis" && docker compose -p "$P" "$@"); }
cleanup() { docker rm -f "$P-aclq" >/dev/null 2>&1; DC down -v --remove-orphans >/dev/null 2>&1; rm -r "$S" 2>/dev/null; }
trap cleanup EXIT

cp -R "$U" "$S/redis"
docker run --rm --init --cpus 1 --memory 512m --user 1000 --entrypoint bash -v "$S/redis:/w" ps-ci:26.04 \
  -c 'cd /w && bash bootstrap/tls-init.sh && bash bootstrap/gen-acl.sh' >"$S/gen.txt" 2>&1 || { echo "FAIL  secret generation"; exit 1; }
export CACHE_UID=1000 CACHE_GID=1000
VIMG="$(lockv "$U/image.lock" valkey.image):$(lockv "$U/image.lock" valkey.tag)@$(lockv "$U/image.lock" valkey.digest)"

vq() { local a; for a in "$@"; do printf '"%s" ' "$(printf '%s' "$a" | sed 's/[\\"]/\\&/g')"; done; printf '\n'; } # valkey-cli double-quoted tokens
authl() { printf 'AUTH %s %s\n' "$1" "$(cat "$2")"; } # the credential rides on the client's STDIN (printf is a builtin: no argv, no environment)
dropok() { awk 'NR==1 && $0=="OK" {next} {print; fflush()}'; }
vc() { # vc <user> <valkey-cli words...>  (TLS, verified against the test CA; AUTH on stdin); prints the reply
  local u="$1"; shift
  { authl "$u" "$S/redis/secrets/${u}_password"; vq "$@"; } |
    docker exec -i "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost 2>&1 | dropok
}
eq() { # eq <label> <wanted> <got>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$2', got '$(printf '%s' "$3" | head -c 140)')"; fi
}
has() { # has <label> <substring> <got>
  case "$3" in *"$2"*) ok "$1";; *) bad "$1 (wanted '$2' in '$(printf '%s' "$3" | head -c 140)')";; esac
}
lacks() { # lacks <label> <substring> <got>
  case "$3" in *"$2"*) bad "$1 (found '$2' in '$(printf '%s' "$3" | head -c 140)')";; *) ok "$1";; esac
}
fcf() { vc app FCALL fill_if_lease 2 "$@"; }   # fcf <value_key> <lease_key> <token> <value> <ttl_ms> <release>
fcp() { vc app FCALL put_if_newer 1 "$@"; }    # fcp <key> <version> <ttl_ms> value|tombstone [value]
hm()  { vc app HMGET "$1" v d | tr '\n' ',' ; } # "v,d," ; a missing field prints an empty element

DC up -d --wait --wait-timeout 60 >/dev/null 2>&1 && ok "stack up (valkey healthy, functions sidecar running)" || { bad "stack did not start"; DC logs --tail 15 2>&1 | tail -n 20; exit 1; }
n=0; lib=""
while [ "$n" -lt 20 ]; do lib="$(vc admin FUNCTION LIST LIBRARYNAME cacheguards)"; case "$lib" in *fill_if_lease*) break;; esac; n=$((n+1)); sleep 1; done
has "the sidecar loaded the library: fill_if_lease" fill_if_lease "$lib"
has "the sidecar loaded the library: put_if_newer" put_if_newer "$lib"

# 1. the loader user
has "loader: FUNCTION LIST works" cacheguards "$(vc loader FUNCTION LIST)"
has "loader: GET refused (no data commands)" NOPERM "$(vc loader GET app:x)"
has "loader: EVAL refused" NOPERM "$(vc loader EVAL 'return 1' 0)"

# 2. denials for the app user, each with a control
vc admin FUNCTION LOAD "#!lua name=other
redis.register_function('anyfn', function(keys, args) return 1 end)" >/dev/null
eq "control: admin can FCALL a function the app was not granted" 1 "$(vc admin FCALL anyfn 0)"
for c in "EVAL x 0" "EVALSHA 0000000000000000000000000000000000000000 0" "EVAL_RO x 0" "SCRIPT LOAD x" "SCRIPT FLUSH" \
         "FUNCTION LIST" "FUNCTION DELETE cacheguards" "FUNCTION FLUSH" "FUNCTION RESTORE x" "FUNCTION DUMP" "FUNCTION STATS" \
         "FCALL_RO fill_if_lease 2 app:k app:l t v 1000" "FCALL anyfn 0" "CONFIG GET maxmemory" "KEYS app:*" "SCAN 0" "FLUSHALL" "WATCH app:k" "MULTI"; do
  read -ra cmd <<<"$c"
  has "app: $c -> refused" NOPERM "$(vc app ${cmd[@]+"${cmd[@]}"})"
done
has "app: FUNCTION LOAD of its own code -> refused" NOPERM "$(vc app FUNCTION LOAD "#!lua name=mine
redis.register_function('x', function() return 1 end)")"
has "app: a guarded call naming a key outside app:* -> refused" NOPERM "$(fcf other:k app:l t v 1000 1)"
has "app: a guarded call whose lease key is outside app:* -> refused" NOPERM "$(fcf app:k other:l t v 1000 1)"
vc admin ACL SETUSER app +eval >/dev/null
eq "control: with +eval granted at runtime the app can EVAL (the refusals above are the ACL)" 1 "$(vc app EVAL 'return 1' 0)"
vc admin ACL SETUSER app -eval >/dev/null
has "app: EVAL refused again after the grant is removed" NOPERM "$(vc app EVAL 'return 1' 0)"
# an ACL selector is a second permission set: prove on the real server that one would really grant what it says
vc admin ACL SETUSER app '(~app:* +eval)' >/dev/null
eq "selector control: an app line carrying (~app:* +eval) really lets the app EVAL (why the check forbids selectors)" 1 "$(vc app EVAL 'return 1' 0)"
vc admin ACL SETUSER app clearselectors >/dev/null
has "selector control: EVAL refused again after clearselectors" NOPERM "$(vc app EVAL 'return 1' 0)"

# a QUOTED token in the ACL FILE: what does the real file parser do? (observed, then asserted: see the README)
aclq() { # aclq <label> <token> <want>: a throwaway server from the pinned image whose ACL file carries <token>; want = grant | rejected
  local h; h="$(printf pw | docker run --rm -i --cpus 1 --user 1000:1000 --entrypoint sh "$VIMG" -c 'sha256sum | cut -d" " -f1')"
  mkdir -p "$S/q"; printf 'user default off\nuser t on #%s ~app:* resetchannels -@all +ping %s\n' "$h" "$2" > "$S/q/q.acl"; chmod 644 "$S/q/q.acl"
  docker rm -f "$P-aclq" >/dev/null 2>&1
  docker run -d --name "$P-aclq" --cpus 1 --memory 256m --user 1000:1000 -v "$S/q:/q:ro" "$VIMG" valkey-server --port 6390 --save "" --aclfile /q/q.acl >/dev/null
  sleep 1.5
  local run lg ev
  run="$(docker inspect -f '{{.State.Running}}' "$P-aclq")"; lg="$(docker logs "$P-aclq" 2>&1 | tail -n 3)"
  if [ "$3" = grant ]; then
    ev="$(printf 'AUTH t pw\nEVAL "return 1" 0\n' | docker exec -i "$P-aclq" valkey-cli -p 6390 2>&1 | dropok)"
    eq "ACL file $1: the file loads and EVAL runs (the token is a real grant)" "true 1" "$run $ev"
  else
    eq "ACL file $1: the server REFUSES to start (the quoted token is not a grant)" false "$run"
    has "ACL file $1: the log names an ACL error" "ACL errors" "$lg"
  fi
  docker rm -f "$P-aclq" >/dev/null 2>&1
}
aclq 'control, +eval unquoted' '+eval' grant
aclq 'with "+eval" double-quoted' '"+eval"' rejected
aclq "with '+eval' single-quoted" "'+eval'" rejected

# 3. cache-aside stale-set race
vc app UNLINK app:v1:t:{a1} app:v1:t:lease:{a1} app:v1:t:{a2} app:v1:t:lease:{a2} app:v1:t:{a3} app:v1:t:lease:{a3} >/dev/null
eq "aside control: reader misses" "" "$(vc app GET app:v1:t:{a1})"
eq "aside control: reader takes the lease (SET NX PX)" OK "$(vc app SET app:v1:t:lease:{a1} tokR NX PX 30000)"
eq "aside control: a second reader is told the lease is held" "" "$(vc app SET app:v1:t:lease:{a1} tokS NX PX 30000)"
eq "aside control: no writer in between -> the fill lands" 1 "$(fcf app:v1:t:{a1} app:v1:t:lease:{a1} tokR old 60000 1)"
eq "aside control: the value is cached" old "$(vc app GET app:v1:t:{a1})"
pt="$(vc app PTTL app:v1:t:{a1})"
{ [ "$pt" -gt 0 ] && [ "$pt" -le 60000 ]; } && ok "aside: the filled key has a TTL (pttl=$pt)" || bad "aside: filled key pttl=$pt"
eq "aside: the lease was single-use (released by the fill)" 0 "$(vc app EXISTS app:v1:t:lease:{a1})"
eq "aside: a duplicate fill with the same token is refused" 0 "$(fcf app:v1:t:{a1} app:v1:t:lease:{a1} tokR dup 60000 1)"
eq "aside: and did not overwrite" old "$(vc app GET app:v1:t:{a1})"
# the race: reader loaded, writer committed and deleted, reader fills late
eq "aside race: reader takes the lease" OK "$(vc app SET app:v1:t:lease:{a2} tokR NX PX 30000)"
eq "aside race: writer deletes the key AND the lease (one UNLINK, atomic; only the lease existed)" 1 "$(vc app UNLINK app:v1:t:{a2} app:v1:t:lease:{a2})"
eq "aside race: the reader's late fill is REFUSED" 0 "$(fcf app:v1:t:{a2} app:v1:t:lease:{a2} tokR stale 60000 1)"
eq "aside race: nothing was cached" 0 "$(vc app EXISTS app:v1:t:{a2})"
# control: the same interleaving with a plain SET leaves the stale value (the race is real)
eq "aside race control: reader takes the lease" OK "$(vc app SET app:v1:t:lease:{a3} tokR NX PX 30000)"
vc app UNLINK app:v1:t:{a3} app:v1:t:lease:{a3} >/dev/null
vc app SET app:v1:t:{a3} stale EX 60 >/dev/null
eq "aside race control: an UNGUARDED late SET caches the stale value" stale "$(vc app GET app:v1:t:{a3})"

# 4. lease token (stampede) and input validation
vc app UNLINK app:v1:t:{s1} app:v1:t:lock:{s1} app:v1:t:{s2} app:v1:t:lock:{s2} >/dev/null
eq "lease: A takes the lease with a 300 ms TTL" OK "$(vc app SET app:v1:t:lock:{s1} tokA NX PX 300)"
sleep 0.6
eq "lease: B takes it after A's expired" OK "$(vc app SET app:v1:t:lock:{s1} tokB NX PX 30000)"
eq "lease: A's late fill (old token) is REFUSED" 0 "$(fcf app:v1:t:{s1} app:v1:t:lock:{s1} tokA fromA 60000 0)"
eq "lease: nothing cached by the late setter" 0 "$(vc app EXISTS app:v1:t:{s1})"
eq "lease: a wrong token is refused" 0 "$(fcf app:v1:t:{s1} app:v1:t:lock:{s1} tokX fromX 60000 0)"
eq "lease: B's fill (release 0) lands" 1 "$(fcf app:v1:t:{s1} app:v1:t:lock:{s1} tokB fromB 60000 0)"
eq "lease: release 0 keeps the lease for its TTL" tokB "$(vc app GET app:v1:t:lock:{s1})"
vc app UNLINK app:v1:t:{s1} app:v1:t:lock:{s1} >/dev/null
eq "lease: after the writer's DEL of both keys B's token fills nothing" 0 "$(fcf app:v1:t:{s1} app:v1:t:lock:{s1} tokB late 60000 0)"
eq "lease: a lease that never existed refuses the fill" 0 "$(fcf app:v1:t:{s2} app:v1:t:lock:{s2} tokB x 60000 0)"
bad_fill() { # bad_fill <label> <token> <ttl_ms> <release> [lease_key]: the lease is held, the input is not valid
  local lease="${5:-}"; [ -n "$lease" ] || lease="app:v1:t:lock:{s2}"
  vc app SET app:v1:t:lock:{s2} tokB PX 30000 >/dev/null
  has "fill_if_lease rejects $1" ERR "$(fcf app:v1:t:{s2} "$lease" "$2" x "$3" "$4")"
  eq "  and stored nothing ($1)" 0 "$(vc app EXISTS app:v1:t:{s2})"
}
bad_fill "ttl 0" tokB 0 1
bad_fill "ttl abc" tokB abc 1
bad_fill "ttl 007" tokB 007 1
bad_fill "ttl -5" tokB -5 1
bad_fill "release 2" tokB 1000 2
bad_fill "an empty token" "" 1000 1
bad_fill "value key equal to lease key" tokB 1000 1 app:v1:t:{s2}

# 5. version guard
vc app UNLINK app:v1:t:{w1} app:v1:t:{w2} app:v1:t:{w3} app:v1:t:{w4} app:v1:t:{w5} app:v1:t:{w6} >/dev/null
eq "version: first put of v5 on an absent key stores" 1 "$(fcp app:v1:t:{w1} 5 60000 value x5)"
eq "version: v5 stored with its value" "5,x5," "$(hm app:v1:t:{w1})"
eq "version: an OLDER put (v3) is refused" 0 "$(fcp app:v1:t:{w1} 3 60000 value x3)"
eq "version: the stored entry is still v5" "5,x5," "$(hm app:v1:t:{w1})"
eq "version: a NEWER put (v7) replaces" 1 "$(fcp app:v1:t:{w1} 7 60000 value x7)"
eq "version: an EQUAL put replaces (reader refill at the same version)" 1 "$(fcp app:v1:t:{w1} 7 60000 value x7b)"
eq "version: equal replaced the value" "7,x7b," "$(hm app:v1:t:{w1})"
pt="$(vc app PTTL app:v1:t:{w1})"
{ [ "$pt" -gt 0 ] && [ "$pt" -le 60000 ]; } && ok "version: the entry has a TTL (pttl=$pt)" || bad "version: entry pttl=$pt"
eq "version: 9 stored" 1 "$(fcp app:v1:t:{w2} 9 60000 value n9)"
eq "version: 10 replaces 9 (a string compare would refuse it)" 1 "$(fcp app:v1:t:{w2} 10 60000 value n10)"
eq "version: 9 after 10 is REFUSED (a numeric-less compare would accept it)" 0 "$(fcp app:v1:t:{w2} 9 60000 value n9b)"
eq "version: 2^53+1 stored" 1 "$(fcp app:v1:t:{w3} 9007199254740993 60000 value big)"
eq "version: 2^53 after 2^53+1 is REFUSED (a double cannot tell them apart)" 0 "$(fcp app:v1:t:{w3} 9007199254740992 60000 value small)"
eq "version: 2^53+2 replaces" 1 "$(fcp app:v1:t:{w3} 9007199254740994 60000 value bigger)"
# tombstone
eq "tombstone: v9 tombstone on a stored v7 replaces it" 1 "$(fcp app:v1:t:{w1} 9 60000 tombstone)"
eq "tombstone: readers see a version and NO value (a miss)" "9,," "$(hm app:v1:t:{w1})"
eq "tombstone: a late older fill (v8) is REFUSED" 0 "$(fcp app:v1:t:{w1} 8 60000 value late)"
eq "tombstone: still no value" "9,," "$(hm app:v1:t:{w1})"
eq "tombstone: a reader's fill at v9 replaces the tombstone" 1 "$(fcp app:v1:t:{w1} 9 60000 value x9)"
eq "tombstone: the value is back" "9,x9," "$(hm app:v1:t:{w1})"
eq "tombstone: an OLDER tombstone does not hide a newer value" 0 "$(fcp app:v1:t:{w1} 8 60000 tombstone)"
eq "tombstone: value kept" "9,x9," "$(hm app:v1:t:{w1})"
# the documented limit: once the entry is gone nothing remembers the version (TTL bound)
vc app UNLINK app:v1:t:{w1} >/dev/null
eq "limit: after a DELETE (or expiry, eviction) an older put is accepted: the TTL is the bound" 1 "$(fcp app:v1:t:{w1} 1 60000 value old)"
# TTL expiry is real: a short TTL entry disappears
eq "ttl: put with 300 ms" 1 "$(fcp app:v1:t:{w4} 1 300 value short)"
sleep 0.6
eq "ttl: the entry expired" 0 "$(vc app EXISTS app:v1:t:{w4})"
# bad input and a foreign type
for v in 007 -1 1.5 abc 12345678901234567890123456789012345678901 ""; do
  has "put_if_newer rejects version '$v'" ERR "$(fcp app:v1:t:{w5} "$v" 60000 value x)"
done
has "put_if_newer rejects ttl 0" ERR "$(fcp app:v1:t:{w5} 1 0 value x)"
has "put_if_newer rejects an unknown mode" ERR "$(fcp app:v1:t:{w5} 1 1000 weird x)"
has "put_if_newer rejects a tombstone with a value" ERR "$(fcp app:v1:t:{w5} 1 1000 tombstone x)"
has "put_if_newer rejects mode value without a value" ERR "$(fcp app:v1:t:{w5} 1 1000 value)"
eq "bad input stored nothing" 0 "$(vc app EXISTS app:v1:t:{w5})"
eq "version 0 is canonical" 1 "$(fcp app:v1:t:{w5} 0 60000 value zero)"
vc app SET app:v1:t:{w6} plain EX 60 >/dev/null
out="$(fcp app:v1:t:{w6} 1 60000 value x)"
case "$out" in *WRONGTYPE*|*ERR*) ok "a plain string at the key is an error, not an overwrite";; *) bad "plain string at the key: $out";; esac
eq "the plain string was not touched" plain "$(vc app GET app:v1:t:{w6})"

# 6. concurrency: 2000 puts of versions 1..2000 in random order from 4 parallel clients
docker exec "$CT" sh -c "awk 'BEGIN{srand(7); n=2000; for(i=1;i<=n;i++)a[i]=i; for(i=n;i>1;i--){j=int(rand()*i)+1;t=a[i];a[i]=a[j];a[j]=t}
  for(i=1;i<=n;i++){print \"FCALL put_if_newer 1 app:v1:t:{storm} \" a[i] \" 60000 value x\" a[i] > \"/data/g\" (i%4); print \"HSET app:v1:t:{storm0} v \" a[i] \" d x\" a[i] > \"/data/u\" (i%4)}}'"
runall() { # runall <file prefix>: four clients in parallel, each replaying its file
  authl app "$S/redis/secrets/app_password" | docker exec -i "$CT" sh -c \
    "read -r c; for i in 0 1 2 3; do { printf '%s\\n' \"\$c\"; cat /data/$1\$i; } | valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost >/dev/null 2>&1 & done; wait"
}
runall g
eq "storm: 2000 guarded puts in random order from 4 clients end at the MAXIMUM version" "2000,x2000," "$(hm app:v1:t:{storm})"
runall u
last="$(vc app HGET app:v1:t:{storm0} v)"
[ "$last" != 2000 ] && ok "storm control: the same storm with an unguarded HSET ends at v$last, not 2000 (the race is real)" || bad "storm control ended at the maximum by chance"

# 7. the library comes back
docker stop -t 1 "$FN" >/dev/null   # the sidecar must not reload it between the delete and the probe
vc admin FUNCTION DELETE cacheguards >/dev/null
has "lifecycle: with the library deleted a guarded fill ERRORS (fills nothing)" ERR "$(fcf app:v1:t:{z1} app:v1:t:lock:{z1} t v 1000 1)"
eq "lifecycle: and nothing was cached" 0 "$(vc app EXISTS app:v1:t:{z1})"
docker start "$FN" >/dev/null
n=0; while [ "$n" -lt 15 ]; do case "$(vc admin FUNCTION LIST LIBRARYNAME cacheguards)" in *fill_if_lease*) break;; esac; n=$((n+1)); sleep 1; done
has "lifecycle: the sidecar reloaded it after the deletion (${n}s)" fill_if_lease "$(vc admin FUNCTION LIST LIBRARYNAME cacheguards)"
docker restart "$CT" >/dev/null
n=0; while [ "$n" -lt 30 ]; do case "$(vc admin FUNCTION LIST LIBRARYNAME cacheguards)" in *fill_if_lease*) break;; esac; n=$((n+1)); sleep 1; done
has "lifecycle: and after a server restart (cold cache, ${n}s)" put_if_newer "$(vc admin FUNCTION LIST LIBRARYNAME cacheguards)"
eq "lifecycle: the guards work again" 1 "$(fcp app:v1:t:{z2} 1 60000 value back)"
lg="$(docker logs "$FN" 2>&1 | tail -n 3)"
has "functions sidecar logs its loads" load-functions "$lg"

# the image used is the pinned one
[ "$(docker inspect -f '{{.Config.Image}}' "$FN")" = "$VIMG" ] && ok "sidecar runs the pinned image" || bad "sidecar image differs from image.lock"
echo "cache-guards-live: PASS $pass FAIL $fail"
[ "$fail" = 0 ]
