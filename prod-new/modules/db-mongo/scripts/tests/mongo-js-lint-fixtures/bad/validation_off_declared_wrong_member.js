const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validationLevel: DECLARED.schemas.items.validationAction });
