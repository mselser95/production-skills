const appdb = db.getSiblingDB("app");
appdb.runCommand({ collMod: "items", index: { name: "ttl", expireAfterSeconds: 1 } });
