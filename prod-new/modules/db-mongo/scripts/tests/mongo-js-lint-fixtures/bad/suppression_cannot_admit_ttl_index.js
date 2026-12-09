const appdb = db.getSiblingDB("app");
// ddl-lint: allow TTL-INDEX the documents are meant to expire
appdb.items.createIndex({ t: 1 }, { name: "t", expireAfterSeconds: 60 });
