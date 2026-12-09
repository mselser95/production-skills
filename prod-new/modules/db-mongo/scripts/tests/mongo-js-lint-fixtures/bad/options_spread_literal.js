const appdb = db.getSiblingDB("app");
const o = {};
appdb.items.createIndex({ a: 1 }, { ...o });
