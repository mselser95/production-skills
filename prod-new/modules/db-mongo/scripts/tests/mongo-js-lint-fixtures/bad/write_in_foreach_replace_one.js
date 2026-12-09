const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach((d) => { appdb.items.replaceOne({ a: 1 }, { a: 2 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); });
