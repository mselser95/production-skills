const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validationAction: "ignore" });
