const appdb = db.getSiblingDB("app");
const o = { name: "t", expireAfterSeconds: 0 };
appdb.items.createIndex({ t: 1 }, o);
