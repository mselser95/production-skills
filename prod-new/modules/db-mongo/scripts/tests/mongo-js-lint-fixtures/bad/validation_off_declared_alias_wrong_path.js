const appdb = db.getSiblingDB("app");
const x = DECLARED.indexes.items;
appdb.createCollection("c", { validationLevel: x.validationLevel });
