/* eslint-env mongo */
// Migration runner (mongosh). Convention: migrations/NNNN_name.js, applied in name order, each
// recorded in app.schema_migrations by name. A migration must itself be idempotent (roll forward).
// Run as the migrator role only. Validators change through collMod inside a migration.
const fs = require("fs");
db.getSiblingDB("admin").auth("migrator", process.env.MIG_PW);
const appdb = db.getSiblingDB("app");
const dir = process.env.MIGRATIONS_DIR || "/migrations";
// The declarative inputs are read HERE, once, and handed to every migration as data (DECLARED): schemas/<collection>.json (the validator) and
// indexes/<collection>.json (the indexes). The runner checks them against each other, so a migration needs no file access and no collection name taken from data.
const readDir = (d) => Object.fromEntries(fs.readdirSync(d).filter((f) => /^[a-z0-9_]+\.json$/.test(f)).map((f) => [f.replace(/\.json$/, ""), JSON.parse(fs.readFileSync(`${d}/${f}`, "utf8"))]));
const schemas = readDir(process.env.SCHEMAS_DIR || "/schemas");
const indexes = readDir(process.env.INDEXES_DIR || "/indexes");
for (const [name, spec] of Object.entries(schemas)) if (spec.collection !== name) throw new Error(`schemas/${name}.json names the collection ${spec.collection}`);
for (const [name, list] of Object.entries(indexes)) {
  if (!schemas[name]) throw new Error(`indexes/${name}.json has no schemas/${name}.json`);
  for (const i of list) if (i.collection !== name) throw new Error(`indexes/${name}.json holds an index of ${i.collection}`);
}
globalThis.DECLARED = { schemas, indexes };
const done = new Set(appdb.schema_migrations.find({}, { _id: 1 }).toArray().map((d) => d._id));
const files = fs.readdirSync(dir).filter((f) => /^\d{4}_[a-z0-9_]+\.js$/.test(f)).sort();
for (const f of files) {
  if (done.has(f)) continue;
  load(`${dir}/${f}`);
  appdb.schema_migrations.insertOne({ _id: f, appliedAt: new Date() });
  print(`applied ${f}`);
}
print(`migrations ok (${files.length} known)`);
