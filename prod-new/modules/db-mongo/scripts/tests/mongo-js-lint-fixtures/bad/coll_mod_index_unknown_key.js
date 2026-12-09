const appdb = db.getSiblingDB("app");
appdb.runCommand({ collMod: "items", index: { name: "x", mystery: 1 } });
