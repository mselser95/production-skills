/* eslint-env mongo */
// Server-side default time limit for READ operations: the MongoDB 8.0 `defaultMaxTimeMS` cluster parameter
// (find, aggregate without $out/$merge, count, distinct, dbHash). Idempotent; run as root by init.sh after the roles.
// 30000 ms is a backstop looser than the client's timeoutMS (CLIENT.md): a client that forgot its timeout cannot
// pin a CPU forever. A per-operation maxTimeMS overrides it: pass a larger one for a long migration read.
// Writes, createIndex and $out/$merge are NOT covered by this parameter.
const admin = db.getSiblingDB("admin");
admin.auth("root", process.env.ROOT_PW);
const r = admin.runCommand({ setClusterParameter: { defaultMaxTimeMS: { readOperations: 30000 } } });
if (!r.ok) throw new Error("setClusterParameter defaultMaxTimeMS failed: " + tojson(r));
print("limits ok");
