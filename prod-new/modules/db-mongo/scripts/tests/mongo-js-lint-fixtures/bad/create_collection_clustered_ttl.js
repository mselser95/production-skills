const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { clusteredIndex: { key: { _id: 1 }, unique: true }, expireAfterSeconds: 1 });
