const appdb = db.getSiblingDB("app");
const n = "t";
appdb.items.createIndex({ a: 1 }, { name: n });
