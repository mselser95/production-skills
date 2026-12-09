const appdb = db.getSiblingDB("app");
appdb.items.runCommand("collMod", { index: { keyPattern: { t: 1 }, expireAfterSeconds: 1 } });
