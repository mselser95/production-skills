const appdb = db.getSiblingDB("app");
// ddl-lint: allow VALIDATION-OFF the collection is being rebuilt tonight
appdb.createCollection("c", { validationLevel: "off" });
