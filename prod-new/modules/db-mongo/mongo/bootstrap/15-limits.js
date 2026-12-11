/* eslint-env mongo */
// Server-side default time limit for READ operations: the MongoDB 8.0 `defaultMaxTimeMS` cluster parameter
// (find, aggregate without $out/$merge, count, distinct, dbHash). Idempotent; run as root by init.sh after the roles.
// 30000 ms is a backstop looser than the client's timeoutMS (CLIENT.md): a client that forgot its timeout cannot
// pin a CPU forever. A per-operation maxTimeMS overrides it: pass a larger one for a long migration read.
// Writes, createIndex and $out/$merge are NOT covered by this parameter.
// The password is read from its secret FILE inside this process: it is on no argv and in no environment (ps, /proc/<pid>/environ, docker inspect).
// mongosh scripts may require() Node built-ins: https://www.mongodb.com/docs/mongodb-shell/write-scripts/ (migrate.js already does for fs).
const secret = (path) => require("fs").readFileSync(path, "utf8").replace(/\n+$/, "");
const admin = db.getSiblingDB("admin");
admin.auth("root", secret("/run/secrets/mongo_root_password"));
// An upgraded deployment can still run featureCompatibilityVersion < 8.0, where the parameter does not exist. Do not abort the rest of
// bootstrap (roles, migrations) for it: say loudly what to run, then re-run init. mongo-live.sh asserts the value on a fresh set.
const fcv = admin.runCommand({ getParameter: 1, featureCompatibilityVersion: 1 }).featureCompatibilityVersion.version;
if (parseFloat(fcv) < 8.0) {
  print("WARN limits: featureCompatibilityVersion " + fcv + " < 8.0, defaultMaxTimeMS NOT set; run db.adminCommand({setFeatureCompatibilityVersion: '8.0', confirm: true}) then re-run mongo-init");
  quit(0);
}
const r = admin.runCommand({ setClusterParameter: { defaultMaxTimeMS: { readOperations: 30000 } } });
if (!r.ok) throw new Error("setClusterParameter defaultMaxTimeMS failed: " + tojson(r));
print("limits ok");
