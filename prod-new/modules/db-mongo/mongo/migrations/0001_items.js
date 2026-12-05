/* eslint-env mongo */
// Creates `items` with its $jsonSchema validator (strict, error) and its indexes, from the
// declarative files schemas/items.json and indexes/items.json. Idempotent.
const fs = require("fs");
const appdb = db.getSiblingDB("app");
const spec = JSON.parse(fs.readFileSync(`${process.env.SCHEMAS_DIR || "/schemas"}/items.json`, "utf8"));
const opts = { validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction };
if (appdb.getCollectionInfos({ name: spec.collection }).length === 0) appdb.createCollection(spec.collection, opts);
else appdb.runCommand({ collMod: spec.collection, ...opts });
const idx = JSON.parse(fs.readFileSync(`${process.env.INDEXES_DIR || "/indexes"}/items.json`, "utf8"));
for (const i of idx) appdb.getCollection(i.collection).createIndex(i.key, { name: i.name, unique: !!i.unique });
