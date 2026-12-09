const appdb = db.getSiblingDB("app");
const o = { name: "t" };
// ddl-lint: allow OPTIONS-UNRESOLVED the options are a constant here
appdb.items.createIndex({ t: 1 }, o);
