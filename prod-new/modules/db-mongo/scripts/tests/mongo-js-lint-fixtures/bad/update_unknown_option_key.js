const appdb = db.getSiblingDB("app");
appdb.items.updateMany({ a: 1 }, { $set: { b: 1 } }, { writeConcern: { w: "majority", wtimeout: 5000 }, mystery: 1 });
