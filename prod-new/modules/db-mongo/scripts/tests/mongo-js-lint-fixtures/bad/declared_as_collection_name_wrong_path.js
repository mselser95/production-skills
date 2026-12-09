const appdb = db.getSiblingDB("app");
appdb.createCollection(DECLARED.schemas.items, { validationLevel: "strict" });
