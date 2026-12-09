const appdb = db.getSiblingDB("app");
appdb.items.runCommand("collMod", { validationLevel: "off" });
