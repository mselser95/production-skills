const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validationAction: DECLARED.schemas.items.validator.validationAction });
