const appdb = db.getSiblingDB("app");
[1, 2].map((d) => appdb.items.createIndex({ a: 1 }, { name: "a_1" }));
