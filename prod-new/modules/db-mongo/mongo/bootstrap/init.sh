#!/usr/bin/env bash
# init.sh - one-shot, idempotent: initiate the single-node set, create root, roles and users,
# apply migrations as the migrator. Runs in mongod's network namespace (localhost exception).
set -euo pipefail
S=/run/secrets
T=(--quiet --tls --tlsCAFile "$S/mongo_ca" --host localhost)
for _ in $(seq 1 60); do mongosh "${T[@]}" --eval 'db.hello().ok' >/dev/null 2>&1 && break; sleep 1; done
mongosh "${T[@]}" --eval 'try { rs.status().ok } catch (e) { rs.initiate({_id: "rs0", members: [{_id: 0, host: "mongo:27017"}]}) }' >/dev/null
for _ in $(seq 1 60); do mongosh "${T[@]}" --eval 'quit(db.hello().isWritablePrimary ? 0 : 1)' >/dev/null 2>&1 && break; sleep 1; done
# Passwords are read from /run/secrets by the scripts themselves (bootstrap/*.js: secret(path)): none is exported, none is on a command line.
mongosh "${T[@]}" --file /bootstrap/05-root.js
mongosh "${T[@]}" --file /bootstrap/10-roles.js
mongosh "${T[@]}" --file /bootstrap/15-limits.js
mongosh "${T[@]}" --file /bootstrap/migrate.js
echo "mongo-init: done"
