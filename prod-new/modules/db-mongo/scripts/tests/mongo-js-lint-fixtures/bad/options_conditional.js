const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ a: 1 }, DECLARED ? { name: "a" } : { name: "b", expireAfterSeconds: 0 });
