const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ createdAt: 1 }, { name: "ttl", expireAfterSeconds: 1 });
