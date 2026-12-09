const appdb = db.getSiblingDB("app");
appdb.items.deleteMany({ a: DECLARED.schemas.items.validator }, { writeConcern: { w: "majority", wtimeout: 5000 } });
