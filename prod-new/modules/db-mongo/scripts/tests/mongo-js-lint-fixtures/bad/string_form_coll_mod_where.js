const appdb = db.getSiblingDB("app");
appdb.items.runCommand("collMod", { validator: { $where: "1" }, validationLevel: "off" });
