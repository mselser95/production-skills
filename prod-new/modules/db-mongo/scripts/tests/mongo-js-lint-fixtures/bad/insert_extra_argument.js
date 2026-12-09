const appdb = db.getSiblingDB("app");
appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }, 1);
