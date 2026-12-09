const appdb = db.getSiblingDB("app");
const spec = DECLARED.schemas.items;
appdb.createCollection(spec.collection, { validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction });
appdb.createCollection("c2", { validationLevel: "strict", validationAction: "error" });
appdb.runCommand({ collMod: spec.collection, validator: spec.validator, validationLevel: spec.validationLevel, validationAction: spec.validationAction });
