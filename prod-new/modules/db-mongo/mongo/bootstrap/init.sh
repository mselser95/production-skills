#!/usr/bin/env bash
# init.sh - one-shot, idempotent: initiate the single-node set, create root, roles and users,
# apply migrations as the migrator. Runs in mongod's network namespace (localhost exception).
set -euo pipefail
S=/run/secrets
T=(--quiet --tls --tlsCAFile "$S/mongo_ca" --host localhost)
for _ in $(seq 1 60); do mongosh "${T[@]}" --eval 'db.hello().ok' >/dev/null 2>&1 && break; sleep 1; done
mongosh "${T[@]}" --eval 'try { rs.status().ok } catch (e) { rs.initiate({_id: "rs0", members: [{_id: 0, host: "mongo:27017"}]}) }' >/dev/null
for _ in $(seq 1 60); do mongosh "${T[@]}" --eval 'quit(db.hello().isWritablePrimary ? 0 : 1)' >/dev/null 2>&1 && break; sleep 1; done
export ROOT_PW APP_PW RO_PW MIG_PW MON_PW BAK_PW
ROOT_PW=$(cat "$S/mongo_root_password"); APP_PW=$(cat "$S/mongo_app_password"); RO_PW=$(cat "$S/mongo_readonly_password")
MIG_PW=$(cat "$S/mongo_migrator_password"); MON_PW=$(cat "$S/mongo_monitor_password"); BAK_PW=$(cat "$S/mongo_backup_password")
# First user through the localhost exception; later runs authenticate instead.
mongosh "${T[@]}" --eval 'const a = db.getSiblingDB("admin"); try { a.auth("root", process.env.ROOT_PW) } catch (e) { a.createUser({user: "root", pwd: process.env.ROOT_PW, roles: ["root"]}) }'
mongosh "${T[@]}" --file /bootstrap/10-roles.js
mongosh "${T[@]}" --file /bootstrap/15-limits.js
mongosh "${T[@]}" --file /bootstrap/migrate.js
echo "mongo-init: done"
