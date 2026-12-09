const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validationLevel: DECLARED.indexes.items[0].validationLevel });
