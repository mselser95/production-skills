const appdb = db.getSiblingDB("app");
appdb.items.runCommand("collMod", { validator: { qty: { $gte: 0 } } });
