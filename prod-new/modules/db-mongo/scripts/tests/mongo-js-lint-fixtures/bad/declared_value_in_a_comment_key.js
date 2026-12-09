const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { comment: DECLARED.indexes.items });
