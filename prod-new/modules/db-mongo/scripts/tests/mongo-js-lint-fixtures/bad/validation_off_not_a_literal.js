const appdb = db.getSiblingDB("app");
const l = "strict";
appdb.createCollection("c", { validationLevel: l });
