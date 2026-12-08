/* eslint-env mongo */
// Creates `items` with its $jsonSchema validator (strict, error) and its indexes. Idempotent.
// The declarative files schemas/items.json and indexes/items.json reach this script as DATA: bootstrap/migrate.js reads them, checks them against each other and
// injects them as DECLARED.schemas / DECLARED.indexes before it loads a migration. A migration therefore never touches the filesystem, `require` or `process`.
const appdb = db.getSiblingDB("app");
const spec = DECLARED.schemas.items;
const opts = { validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction };
if (appdb.getCollectionInfos({ name: spec.collection }).length === 0) appdb.createCollection(spec.collection, opts);
else appdb.runCommand({ collMod: spec.collection, validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction });
for (const i of DECLARED.indexes.items) appdb.items.createIndex(i.key, { name: i.name, unique: !!i.unique });
