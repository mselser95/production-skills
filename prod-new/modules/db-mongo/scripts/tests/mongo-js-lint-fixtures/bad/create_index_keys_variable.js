const appdb = db.getSiblingDB("app");
const k = { a: 1 };
appdb.items.createIndex(k, { name: "a_1" });
