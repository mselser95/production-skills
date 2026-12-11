/* eslint-env mongo */
// Migration runner (mongosh). Convention: migrations/NNNN_name.js, applied in name order, each
// recorded in app.schema_migrations by name. A migration must itself be idempotent (roll forward).
// Run as the migrator role only. Validators change through collMod inside a migration.
//
// The whole runner is ONE function scope: none of its bindings (fs, readDir, dir, schemas, indexes, appdb, ...) exists in the global scope that load() runs a migration in, so a
// migration cannot name them (the lint refuses those names as well: SHADOWS-GLOBAL). The one thing handed over is globalThis.DECLARED, DEEP-FROZEN so a migration cannot
// change the declarative data a later migration reads, and DELETED when the last migration has run (or one has thrown).
(() => {
  const fs = require("fs");
  const secret = (path) => fs.readFileSync(path, "utf8").replace(/\n+$/, "");   // the password is read from its secret FILE here: on no argv, in no environment (https://www.mongodb.com/docs/mongodb-shell/write-scripts/)
  db.getSiblingDB("admin").auth("migrator", secret("/run/secrets/mongo_migrator_password"));
  const appdb = db.getSiblingDB("app");
  const dir = process.env.MIGRATIONS_DIR || "/migrations";
  // The declarative inputs are read HERE, once, and handed to every migration as data (DECLARED): schemas/<collection>.json (the validator) and
  // indexes/<collection>.json (the indexes). The runner checks them against each other, so a migration needs no file access and no collection name taken from data.
  const readDir = (d) => Object.fromEntries(fs.readdirSync(d).filter((f) => /^[a-z0-9_]+\.json$/.test(f)).map((f) => [f.replace(/\.json$/, ""), JSON.parse(fs.readFileSync(`${d}/${f}`, "utf8"))]));
  const deepFreeze = (o) => {
    if (o !== null && typeof o === "object" && !Object.isFrozen(o)) {
      Object.freeze(o);
      for (const v of Object.values(o)) deepFreeze(v);
    }
    return o;
  };
  const schemas = readDir(process.env.SCHEMAS_DIR || "/schemas");
  const indexes = readDir(process.env.INDEXES_DIR || "/indexes");
  for (const [name, spec] of Object.entries(schemas)) if (spec.collection !== name) throw new Error(`schemas/${name}.json names the collection ${spec.collection}`);
  for (const [name, list] of Object.entries(indexes)) {
    if (!schemas[name]) throw new Error(`indexes/${name}.json has no schemas/${name}.json`);
    for (const i of list) if (i.collection !== name) throw new Error(`indexes/${name}.json holds an index of ${i.collection}`);
  }
  const done = new Set(appdb.schema_migrations.find({}, { _id: 1 }).toArray().map((d) => d._id));
  const files = fs.readdirSync(dir).filter((f) => /^\d{4}_[a-z0-9_]+\.js$/.test(f)).sort();
  globalThis.DECLARED = deepFreeze({ schemas, indexes });
  try {
    for (const f of files) {
      if (done.has(f)) continue;
      load(`${dir}/${f}`);
      appdb.schema_migrations.insertOne({ _id: f, appliedAt: new Date() });
      print(`applied ${f}`);
    }
  } finally {
    delete globalThis.DECLARED;
  }
  print(`migrations ok (${files.length} known)`);
})();
