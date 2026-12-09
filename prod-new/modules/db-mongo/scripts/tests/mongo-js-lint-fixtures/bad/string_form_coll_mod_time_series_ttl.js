const appdb = db.getSiblingDB("app");
appdb.items.runCommand("collMod", { expireAfterSeconds: 1 });
