/* eslint-env mongo */
// Creates `items` with its $jsonSchema validator (strict, error) and its indexes, from the
// declarative files schemas/items.json and indexes/items.json. Idempotent.
// ddl-lint: allow UNRECOGNISED-OPERATION reads the two declarative files mounted by compose.yml; the only require() of the migration, checked by hand
const fs = require("fs");
const appdb = db.getSiblingDB("app");
// ddl-lint: allow UNRECOGNISED-OPERATION the two paths come from compose.yml (SCHEMAS_DIR), the file name is a literal
const spec = JSON.parse(fs.readFileSync(`${process.env.SCHEMAS_DIR || "/schemas"}/items.json`, "utf8"));
const opts = { validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction };
if (appdb.getCollectionInfos({ name: spec.collection }).length === 0) appdb.createCollection(spec.collection, opts);
else appdb.runCommand({ collMod: spec.collection, ...opts });
// ddl-lint: allow UNRECOGNISED-OPERATION the two paths come from compose.yml (INDEXES_DIR), the file name is a literal
const idx = JSON.parse(fs.readFileSync(`${process.env.INDEXES_DIR || "/indexes"}/items.json`, "utf8"));
// ddl-lint: allow UNRECOGNISED-OPERATION the collection name is data of indexes/items.json, whose collections mongo-check.sh (QUERIES) ties to schemas/
for (const i of idx) appdb.getCollection(i.collection).createIndex(i.key, { name: i.name, unique: !!i.unique });
