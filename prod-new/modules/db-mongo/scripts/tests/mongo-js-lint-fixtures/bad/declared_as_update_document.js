const appdb = db.getSiblingDB("app");
appdb.items.updateMany({ a: 1 }, DECLARED.schemas.items, { writeConcern: { w: "majority", wtimeout: 5000 } });
