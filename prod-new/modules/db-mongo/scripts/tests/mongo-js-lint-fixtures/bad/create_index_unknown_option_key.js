const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ a: 1 }, { name: "a_1", weights: { a: 1 } });
