const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach((d) => { [1].forEach((e) => { appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); }); });
