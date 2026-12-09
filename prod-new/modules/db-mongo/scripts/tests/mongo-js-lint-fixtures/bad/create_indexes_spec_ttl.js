const appdb = db.getSiblingDB("app");
appdb.items.createIndexes([{ a: 1 }], { name: "a", expireAfterSeconds: 5 });
