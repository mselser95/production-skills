const appdb = db.getSiblingDB("app");
appdb.items.deleteMany({ a: DECLARED }, { writeConcern: { w: "majority", wtimeout: 5000 } });
