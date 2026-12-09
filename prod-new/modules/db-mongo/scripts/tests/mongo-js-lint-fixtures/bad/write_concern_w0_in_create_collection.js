const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { writeConcern: { w: 0 } });
