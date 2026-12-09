const appdb = db.getSiblingDB("app");
appdb.runCommand({ create: "v", viewOn: "secrets", pipeline: [] });
