const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach((d) => appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }));
