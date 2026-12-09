const appdb = db.getSiblingDB("app");
appdb.runCommand({ create: "c", validationAction: "warn" });
