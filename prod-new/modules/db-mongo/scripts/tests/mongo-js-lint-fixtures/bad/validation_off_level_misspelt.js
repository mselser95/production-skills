const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validationLevel: "strikt" });
