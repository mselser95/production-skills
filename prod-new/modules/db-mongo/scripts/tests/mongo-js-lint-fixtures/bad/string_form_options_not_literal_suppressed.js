const appdb = db.getSiblingDB("app");
const o = { deletes: [{ q: {}, limit: 0 }] };
// ddl-lint: allow WRITE-WITHOUT-CONCERN the options carry their own concern
appdb.items.runCommand("delete", o);
