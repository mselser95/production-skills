const appdb = db.getSiblingDB("app");
appdb.items.runCommand("create", { validationLevel: "off" });
