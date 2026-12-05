/* eslint-env mongo */
// Migration runner (mongosh). Convention: migrations/NNNN_name.js, applied in name order, each
// recorded in app.schema_migrations by name. A migration must itself be idempotent (roll forward).
// Run as the migrator role only. Validators change through collMod inside a migration.
const fs = require("fs");
db.getSiblingDB("admin").auth("migrator", process.env.MIG_PW);
const appdb = db.getSiblingDB("app");
const dir = process.env.MIGRATIONS_DIR || "/migrations";
const done = new Set(appdb.schema_migrations.find({}, { _id: 1 }).toArray().map((d) => d._id));
const files = fs.readdirSync(dir).filter((f) => /^\d{4}_[a-z0-9_]+\.js$/.test(f)).sort();
for (const f of files) {
  if (done.has(f)) continue;
  load(`${dir}/${f}`);
  appdb.schema_migrations.insertOne({ _id: f, appliedAt: new Date() });
  print(`applied ${f}`);
}
print(`migrations ok (${files.length} known)`);
