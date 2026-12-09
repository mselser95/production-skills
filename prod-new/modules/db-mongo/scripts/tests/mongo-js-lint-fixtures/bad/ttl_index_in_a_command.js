const appdb = db.getSiblingDB("app");
appdb.runCommand({ createIndexes: "items", indexes: [{ key: { createdAt: 1 }, name: "ttl", expireAfterSeconds: 1 }] });
