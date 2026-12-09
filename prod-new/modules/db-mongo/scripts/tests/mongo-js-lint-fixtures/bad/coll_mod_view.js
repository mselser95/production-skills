const appdb = db.getSiblingDB("app");
appdb.runCommand({ collMod: "v", viewOn: "secrets", pipeline: [] });
