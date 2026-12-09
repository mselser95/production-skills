const appdb = db.getSiblingDB("app");
appdb.createCollection("v", DECLARED.indexes.items[0]);
