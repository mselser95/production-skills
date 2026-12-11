/* eslint-env mongo */
// Least-privilege roles and users. Idempotent. Run as root by init.sh.
// The password is read from its secret FILE inside this process: it is on no argv and in no environment (ps, /proc/<pid>/environ, docker inspect).
// mongosh scripts may require() Node built-ins: https://www.mongodb.com/docs/mongodb-shell/write-scripts/ (migrate.js already does for fs).
const secret = (path) => require("fs").readFileSync(path, "utf8").replace(/\n+$/, "");
// app has NO createIndex / collMod / dropCollection: it cannot drop a validator or an index.
const admin = db.getSiblingDB("admin");
admin.auth("root", secret("/run/secrets/mongo_root_password"));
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
  ["app", secret("/run/secrets/mongo_app_password"), [{ role: "appRW", db: "admin" }]],
  ["readonly", secret("/run/secrets/mongo_readonly_password"), [{ role: "read", db: APPDB }]],
  ["migrator", secret("/run/secrets/mongo_migrator_password"), [{ role: "migratorRole", db: "admin" }]],
  ["monitor", secret("/run/secrets/mongo_monitor_password"), [{ role: "clusterMonitor", db: "admin" }, { role: "read", db: "local" }]],
  ["backup", secret("/run/secrets/mongo_backup_password"), [{ role: "backup", db: "admin" }, { role: "backupNoLimit", db: "admin" }]],
];
for (const [user, pwd, grants] of users) {
  if (admin.getUser(user)) admin.updateUser(user, { pwd, roles: grants });
  else admin.createUser({ user, pwd, roles: grants });
}
print("roles ok");
