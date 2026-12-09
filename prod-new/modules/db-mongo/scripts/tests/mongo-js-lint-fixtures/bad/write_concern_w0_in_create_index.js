const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ a: 1 }, { name: "a", writeConcern: { w: 0 } });
