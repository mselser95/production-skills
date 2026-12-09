const appdb = db.getSiblingDB("app");
const n = "c";
appdb.createCollection(n, { validationLevel: "strict" });
