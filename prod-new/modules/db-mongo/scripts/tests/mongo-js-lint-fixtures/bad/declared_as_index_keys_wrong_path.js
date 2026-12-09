const appdb = db.getSiblingDB("app");
appdb.items.createIndex(DECLARED.schemas.items, { name: "x" });
