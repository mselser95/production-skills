const appdb = db.getSiblingDB("app");
appdb.items.deleteMany({ a: Math.random() }, { writeConcern: { w: "majority", wtimeout: 5000 } });
