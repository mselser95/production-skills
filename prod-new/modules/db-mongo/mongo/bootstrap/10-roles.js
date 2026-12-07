/* eslint-env mongo */
// Least-privilege roles and users. Idempotent. Run as root by init.sh.
// app has NO createIndex / collMod / dropCollection: it cannot drop a validator or an index.
const admin = db.getSiblingDB("admin");
admin.auth("root", process.env.ROOT_PW);
const APPDB = "app";
const onApp = { db: APPDB, collection: "" };
const roles = {
  appRW: [{ resource: onApp, actions: ["find", "insert", "update", "remove"] }],
  migratorRole: [{
    resource: onApp,
    actions: ["find", "insert", "update", "remove", "createCollection", "createIndex", "dropIndex", "collMod", "listCollections", "listIndexes"],
  }],
  // mongodump cannot pass maxTimeMS, so the default read limit (bootstrap/15-limits.js) would cut a large dump: this ONE action exempts its holder.
  backupNoLimit: [{ resource: { cluster: true }, actions: ["bypassDefaultMaxTimeMS"] }],
};
for (const [name, privileges] of Object.entries(roles)) {
  if (admin.getRole(name)) admin.updateRole(name, { privileges, roles: [] });
  else admin.createRole({ role: name, privileges, roles: [] });
}
const users = [
  ["app", process.env.APP_PW, [{ role: "appRW", db: "admin" }]],
  ["readonly", process.env.RO_PW, [{ role: "read", db: APPDB }]],
  ["migrator", process.env.MIG_PW, [{ role: "migratorRole", db: "admin" }]],
  ["monitor", process.env.MON_PW, [{ role: "clusterMonitor", db: "admin" }, { role: "read", db: "local" }]],
  ["backup", process.env.BAK_PW, [{ role: "backup", db: "admin" }, { role: "backupNoLimit", db: "admin" }]],
];
for (const [user, pwd, grants] of users) {
  if (admin.getUser(user)) admin.updateUser(user, { pwd, roles: grants });
  else admin.createUser({ user, pwd, roles: grants });
}
print("roles ok");
