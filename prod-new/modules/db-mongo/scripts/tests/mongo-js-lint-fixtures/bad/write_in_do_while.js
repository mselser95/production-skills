const appdb = db.getSiblingDB("app");
do { appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); } while (false);
