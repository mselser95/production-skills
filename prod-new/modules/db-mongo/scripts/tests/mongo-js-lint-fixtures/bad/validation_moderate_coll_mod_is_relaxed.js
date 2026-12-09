const appdb = db.getSiblingDB("app");
appdb.runCommand({ collMod: "items", validationLevel: "moderate" });
