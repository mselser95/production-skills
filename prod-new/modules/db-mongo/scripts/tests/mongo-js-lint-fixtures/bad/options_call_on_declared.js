const appdb = db.getSiblingDB("app");
appdb.items.createIndex({ a: 1 }, DECLARED.indexes.items.at(0));
