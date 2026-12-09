const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ a: 1 }, { name: DECLARED.schemas.items.validator });
