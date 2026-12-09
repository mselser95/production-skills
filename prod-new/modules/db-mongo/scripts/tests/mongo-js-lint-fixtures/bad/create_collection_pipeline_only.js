const appdb = db.getSiblingDB("app");
appdb.createCollection("v", { pipeline: [] });
