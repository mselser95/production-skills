const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { capped: true, size: 1000 });
