const appdb = db.getSiblingDB("app");
appdb.createCollection("v", { viewOn: "secrets", pipeline: [] });
