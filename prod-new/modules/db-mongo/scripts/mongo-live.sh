#!/usr/bin/env bash
# mongo-live.sh - NOT in the hermetic selftest. Brings the module up for real (single-node replica
# set, keyFile, TLS, SCRAM), then proves: mongod options, least-privilege roles (allowed AND
# denied), default read limit and profiler options, backup.sh + restore, validator rejects bad documents, the explain gate passes on the workload AND fails on
# a COLLSCAN, TLS/auth are enforced, the exporter exposes every name in required-metrics.txt.
# Needs docker and the pinned images only. Prints `PASS|FAIL <what>`; exit 1 on any FAIL.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MONGO=$HERE/../mongo
IMG=$(awk -F' = ' '$1=="mongo.tag"{t=$2} $1=="mongo.digest"{d=$2} END{print "mongo:" t "@" d}' "$MONGO/image.lock")
CI_IMG=${CI_IMAGE:-ps-ci:26.04}
P=${LIVE_PROJECT:-mdbmongolive}
W=$(mktemp -d "${TMPDIR:-/tmp}/mongo-live.XXXXXX") ; S=$W/secrets ; C=$P-mongo-1 ; X=$P-exporter-1
FAILS=0
LIMIT_LOWERED=0
setlimit() { msh root --eval "db.adminCommand({setClusterParameter: {defaultMaxTimeMS: {readOperations: $1}}}).ok === 1 ? \"SET\" : \"FAIL\""; }
cleanup() {
  [ "$LIMIT_LOWERED" = 0 ] || setlimit 30000 >/dev/null 2>&1   # a failure mid-test must not leave the 1 ms limit behind
  (cd "$W/mongo" 2>/dev/null && MONGO_SECRETS_DIR=$S docker compose -p "$P" -f compose.yml -f compose.observability.yml down -v --remove-orphans >/dev/null 2>&1)
  rm -rf "$W"
}
trap cleanup EXIT
ok()   { echo "PASS $1"; }
bad()  { echo "FAIL $1"; FAILS=$((FAILS+1)); }
want() { # want DESC EXPECTED_SUBSTRING ACTUAL
  case "$3" in *"$2"*) ok "$1";; *) bad "$1 (wanted '$2', got '$(printf %s "$3" | tail -n 3 | tr '\n' ' ' | cut -c1-200)')";; esac
}
# Passwords reach mongosh / mongodump / mongorestore through a 0600 FILE on the container's tmpfs, written from STDIN (docker exec -i): never `-p`, never `-e PW=`, so
# neither the host's docker CLI argv nor the container's process list / environment / `docker inspect` carries one.
#   mongosh: the --eval gets a prelude that reads the file inside the shell and calls auth (a Node require of fs; https://www.mongodb.com/docs/mongodb-shell/write-scripts/).
#   mongodump / mongorestore: --config <yaml file> with a `password:` key (https://www.mongodb.com/docs/database-tools/mongodump/#std-option-mongodump.--config), as backup.sh does.
# UNPROVEN in the image until a live run: that require("fs") works inside --eval and that the auth prelude authenticates every msh user.
putpw() { # putpw <user> : the password file /tmp/live-pw-<user> in the mongo container
  docker exec -i "$C" sh -c 'umask 077; cat > "/tmp/live-pw-$0"' "$1" <"$S/mongo_$1_password"
}
authpre() { printf 'db.getSiblingDB("admin").auth("%s", require("fs").readFileSync("/tmp/live-pw-%s", "utf8").replace(/\n+$/, ""));\n' "$1" "$1"; }
mkcfg() { # mkcfg <user> <path> : a mongodump/mongorestore --config file ("password: '<pw>'", ' doubled) from the secret file, via stdin
  { printf "password: '"; sed "s/'/''/g" "$S/mongo_$1_password" | tr -d '\n'; printf "'\n"; } | docker exec -i "$C" sh -c 'umask 077; cat > "$0"' "$2"
}
msh() { local u=$1; [[ ${2:-} == --eval && $# -eq 3 ]] || { echo "msh: usage: msh <user> --eval <js>"; return 2; }
  putpw "$u"
  docker exec -i -e HOME=/tmp "$C" mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --authenticationDatabase admin --eval "$(authpre "$u")$3" 2>&1
}

mkdir -p "$S" "$W/mongo" && cp -R "$MONGO/." "$W/mongo/" && rm -rf "$W/mongo/secrets"/* 
docker run --rm --init --cpus 1 --memory 1g -u "$(id -u):$(id -g)" -v "$S:/out" -v "$MONGO/bootstrap:/b:ro" --entrypoint bash "$IMG" /b/tls-init.sh /out >/dev/null || { bad "tls-init"; exit 1; }
chmod 0444 "$S"/*   # dev only: the container user is not the host user
cd "$W/mongo" || exit 1
export MONGO_SECRETS_DIR=$S
docker compose -p "$P" -f compose.yml config -q || { bad "compose config"; exit 1; }
docker compose -p "$P" -f compose.yml up -d >"$W/up.log" 2>&1 || { bad "compose up"; tail -n 8 "$W/up.log"; exit 1; }
rc=$(timeout 150 docker wait "$P-mongo-init-1")
[ "$rc" = 0 ] && ok "init one-shot exited 0 (rs.initiate, root, roles, migrations)" || { bad "init exit $rc"; docker logs "$P-mongo-init-1" 2>&1 | tail -n 15; docker logs "$C" 2>&1 | tail -n 5; exit 1; }
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do [ "$(docker inspect -f '{{.State.Health.Status}}' "$C")" = healthy ] && break; sleep 2; done
want "healthcheck (isWritablePrimary) healthy" healthy "$(docker inspect -f '{{.State.Health.Status}}' "$C")"

o=$(msh root --eval 'const p = db.adminCommand({getCmdLineOpts: 1}).parsed; print([p.security.authorization, p.net.tls.mode, p.security.javascriptEnabled, p.replication.replSetName].join(","))')
want "mongod options: auth, requireTLS, no JS, rs0" "enabled,requireTLS,false,rs0" "$o"
o=$(msh root --eval 'const p = db.adminCommand({getCmdLineOpts: 1}).parsed.operationProfiling; print([p.mode, p.slowOpThresholdMs].join(","))')
want "profiler options: slowOp,100" "slowOp,100" "$o"
want "defaultMaxTimeMS readOperations is 30000 (bootstrap/15-limits.js)" "30000" "$(msh monitor --eval 'printjson(db.adminCommand({getClusterParameter: "defaultMaxTimeMS"}).clusterParameters[0].readOperations)')"
# UNVERIFIED claim (README, RUNBOOK): clusterMonitor can find on system.profile. An empty or absent collection is fine; Unauthorized is not.
want "monitor can read system.profile (no Unauthorized)" "ALLOWED" "$(msh monitor --eval 'try { db.getSiblingDB("app").system.profile.find().limit(1).toArray(); print("ALLOWED") } catch (e) { print("DENIED " + (e.codeName || e.code)) }')"
want "single-node set has a primary" "true" "$(msh monitor --eval 'print(db.hello().isWritablePrimary)')"
want "CONTROL: the same hello WITH TLS returns isWritablePrimary" "isWritablePrimary" "$(docker exec -e HOME=/tmp "$C" mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --eval 'printjson(db.hello())' 2>&1)"
o=$(docker exec -e HOME=/tmp "$C" mongosh --quiet "mongodb://localhost:27017/?serverSelectionTimeoutMS=4000&directConnection=true" --eval 'printjson(db.hello())' 2>&1)
echo "info: plaintext attempt said: $(printf %s "$o" | head -c 160 | tr '\n' ' ')"
case "$o" in *isWritablePrimary*) bad "plaintext accepted";; *"MongoServerSelectionError: connection <monitor> to 127.0.0.1:27017 closed"*) ok "plaintext refused with the TLS-required error";; *) bad "plaintext output is not the TLS-required error: $(printf %s "$o" | head -c 120)";; esac
o=$(docker exec -e HOME=/tmp "$C" mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --authenticationDatabase admin -u app -p wrong --eval 'db.getSiblingDB("app").items.countDocuments({})' 2>&1)
want "wrong password rejected" "Authentication failed" "$o"
want "unauthenticated read rejected" "requires authentication" "$(docker exec -e HOME=/tmp "$C" mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --eval 'try { db.getSiblingDB("app").items.findOne() } catch (e) { print(e.message) }' 2>&1)"

den() { want "$1" "DENIED Unauthorized" "$(msh "$2" --eval "try { $3; print('ALLOWED') } catch (e) { print('DENIED ' + (e.codeName || e.code)) }")"; }
den "app cannot createIndex" app 'db.getSiblingDB("app").items.createIndex({note: 1})'
den "app cannot collMod (drop the validator)" app 'db.getSiblingDB("app").runCommand({collMod: "items", validator: {}})'
den "app cannot drop the collection" app 'db.getSiblingDB("app").items.drop()'
den "readonly cannot insert" readonly 'db.getSiblingDB("app").items.insertOne({sku: "x", qty: NumberInt(1), createdAt: new Date()})'
den "app cannot grantRolesToUser" app 'db.getSiblingDB("admin").grantRolesToUser("app", [{role: "root", db: "admin"}])'
den "app cannot createUser" app 'db.getSiblingDB("admin").createUser({user: "evil", pwd: "x", roles: []})'
den "monitor cannot read the app db" monitor 'db.getSiblingDB("app").items.findOne()'
den "backup cannot insert" backup 'db.getSiblingDB("app").items.insertOne({sku: "x", qty: NumberInt(1), createdAt: new Date()})'
den "migrator cannot dropDatabase" migrator 'db.getSiblingDB("app").dropDatabase()'
want "migrator CAN createIndex" "ALLOWED" "$(msh migrator --eval 'try { db.getSiblingDB("app").items.createIndex({note: 1}, {name: "tmp_note"}); db.getSiblingDB("app").items.dropIndex("tmp_note"); print("ALLOWED") } catch (e) { print("DENIED " + e.codeName) }')"

ins() { msh app --eval "try { db.getSiblingDB('app').items.insertOne($2); print('ALLOWED') } catch (e) { print('DENIED ' + (e.codeName || e.code)) }"; }
want "validator accepts a valid document" "ALLOWED" "$(ins x '{sku: "ok-1", qty: NumberInt(1), createdAt: new Date()}')"
want "validator rejects an extra field (additionalProperties:false)" "DENIED 121" "$(ins x '{sku: "ok-2", qty: NumberInt(1), createdAt: new Date(), evil: 1}')"
want "validator rejects a wrong type" "DENIED 121" "$(ins x '{sku: "ok-3", qty: "1", createdAt: new Date()}')"
want "validator rejects a missing required field" "DENIED 121" "$(ins x '{qty: NumberInt(1), createdAt: new Date()}')"
want "validationLevel strict / action error" "strict,error" "$(msh readonly --eval 'const o = db.getSiblingDB("app").getCollectionInfos({name: "items"})[0].options; print(o.validationLevel + "," + o.validationAction)')"

want "seed 500 documents as app" "ALLOWED" "$(msh app --eval 'const d = []; for (let i = 0; i < 500; i++) d.push({sku: "sku-" + i, qty: NumberInt(i % 50), createdAt: new Date(Date.now() + i)}); db.getSiblingDB("app").items.insertMany(d); print("ALLOWED")')"
Q=$(cat "$MONGO/queries/items.json")
IX=$(cat "$MONGO/indexes/items.json")
eg() { local q=$1; putpw readonly
  { authpre readonly; cat "$MONGO/gates/explain-check.js"; } | docker exec -i -e HOME=/tmp -e QUERIES_JSON="$q" -e INDEXES_JSON="${2-$IX}" "$C" mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --authenticationDatabase admin 2>&1; echo "rc=$?"; }
o=$(eg "$Q" | tr -d '\r'); want "explain gate passes on the workload (rc=0)" "rc=0" "$o"; want "explain gate used the index (no COLLSCAN)" "PASS recent-by-qty [LIMIT>FETCH>IXSCAN" "$o"
o=$(eg '{"maxExaminedPerReturned":10,"queries":[{"name":"unindexed","collection":"items","filter":{"note":"zzz"}}]}' "[]"); want "explain gate FAILS on a COLLSCAN: line" "FAIL unindexed: COLLSCAN" "$o"; want "explain gate FAILS on a COLLSCAN: rc=1" "rc=1" "$o"
o=$(eg '{"maxExaminedPerReturned":10,"queries":[{"name":"memsort","collection":"items","filter":{"qty":{"$gte":0}},"sort":{"note":1}}]}' "[]"); want "explain gate FAILS on an in-memory SORT: line" "FAIL memsort: in-memory SORT" "$o"; want "explain gate FAILS on an in-memory SORT: rc=1" "rc=1" "$o"
o=$(eg '{"maxExaminedPerReturned":10,"queries":[{"name":"by-sku","collection":"items","filter":{"sku":"sku-42"}}]}'); want "explain gate FAILS on a declared index no query uses" "FAIL unused index qty_1_createdAt_-1" "$o"

docker compose -p "$P" -f compose.yml -f compose.observability.yml up -d exporter >/dev/null 2>&1 || bad "exporter up"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  docker run --rm --cpus 2 --user "$(id -u):$(id -g)" --network "container:$X" "$CI_IMG" curl -sf localhost:9216/metrics > "$W/scrape.txt" 2>/dev/null && grep -q '^mongodb_up{[^}]*} 1' "$W/scrape.txt" && break; sleep 2
done
[ -n "${SCRAPE_OUT:-}" ] && cp "$W/scrape.txt" "$SCRAPE_OUT"
want "exporter reports mongodb_up 1" "} 1" "$(grep '^mongodb_up' "$W/scrape.txt")"
missing() { local m out=""
  while read -r m; do grep -Eq "^${m}([{ ])" "$W/scrape.txt" || out="$out $m"; done < <(sed -e 's/#.*//' "$1" | awk 'NF{print $1}')
  printf '%s' "$out"; }
miss=$(missing "$MONGO/observability/required-metrics.txt")
if [ -z "$miss" ]; then ok "scrape contains every required metric"; else bad "required metrics absent from the scrape:$miss"; fi
printf 'mongodb_up\nmongodb_renamed_metric_x\n' > "$W/bogus.txt"
want "required-metrics check is RED on a renamed metric" "mongodb_renamed_metric_x" "$(missing "$W/bogus.txt")"

# backup / restore round trip: dump the whole set with the oplog, restore one namespace elsewhere.
if docker exec "$C" sh -c 'command -v mongodump && command -v mongorestore' >/dev/null 2>&1; then
  mkcfg root /tmp/dump-root.cfg
  X="--config /tmp/dump-root.cfg --host localhost --ssl --sslCAFile /run/secrets/mongo_ca --authenticationDatabase admin -u root"
  docker exec -e HOME=/tmp "$C" sh -c "mongodump $X --oplog --archive=/tmp/d.gz --gzip && mongorestore $X --archive=/tmp/d.gz --gzip --nsInclude=app.items --nsFrom=app.items --nsTo=restored.items" >"$W/br.log" 2>&1; tail -n 6 "$W/br.log" | cut -c1-200
  want "restore round trip: document count equal" "501,501" "$(msh root --eval 'print(db.getSiblingDB("app").items.countDocuments({}) + "," + db.getSiblingDB("restored").items.countDocuments({}))')"
else echo "SKIP backup round trip: mongodump/mongorestore not in the image"; fi
# backup.sh as the least-privilege backup user, under a 1 ms default read limit: only the bypassDefaultMaxTimeMS action (role backupNoLimit)
# lets mongodump finish. The archive is 0600 owned by the container uid, so the host never reads it: a throwaway container does (rdb).
chmod 0777 "$W/mongo/backups"
rdb() { docker run --rm -i --cpus 2 -u 999:999 -v "$W/mongo/backups:/b:ro" --entrypoint "$1" "$IMG" "${@:2}"; }
LIMIT_LOWERED=1; want "default read limit lowered to 1 ms" "SET" "$(setlimit 1)"
want "negative control: a non-bypass user's slow read is aborted at 1 ms" "MaxTimeMSExpired" "$(msh app --eval 'try { db.getSiblingDB("app").items.aggregate([{$set: {x: {$range: [0, 3000]}}}, {$unwind: "$x"}, {$group: {_id: null, c: {$sum: 1}}}]).toArray(); print("ALLOWED") } catch (e) { print("DENIED " + (e.codeName || e.code)) }')"
if docker compose -p "$P" -f compose.yml run --rm --no-deps -T mongo-backup backup live1 >"$W/bak.log" 2>&1; then ok "backup.sh backup exits 0 under a 1 ms default limit"; else bad "backup.sh backup failed: $(tail -n 3 "$W/bak.log" | tr '\n' ' ')"; fi
LIMIT_LOWERED=0; want "default read limit restored to 30000" "SET" "$(setlimit 30000)"
want "backup.sh wrote the freshness metric, readable by a non-owner (mode 0644)" "mongo_backup_last_success_timestamp_seconds " "$(cat "$W/mongo/backups/backup_last_success.prom" 2>/dev/null)"
if rdb test -s /b/live1.archive.gz >/dev/null 2>&1; then
  mkcfg root /tmp/dump-root.cfg
  rdb cat /b/live1.archive.gz | docker exec -i -e HOME=/tmp "$C" mongorestore --config /tmp/dump-root.cfg --host localhost --ssl --sslCAFile /run/secrets/mongo_ca --authenticationDatabase admin -u root --archive --gzip --nsInclude=app.items --nsFrom=app.items --nsTo=restored2.items >"$W/br2.log" 2>&1
  want "restore of the backup.sh archive: document count equal" "501,501" "$(msh root --eval 'print(db.getSiblingDB("app").items.countDocuments({}) + "," + db.getSiblingDB("restored2").items.countDocuments({}))')"
else bad "backup.sh produced no non-empty archive"; fi
echo "live: $FAILS failure(s)"
[ "$FAILS" = 0 ]
