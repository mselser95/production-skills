const appdb = db.getSiblingDB("app");
for (const d of [1, 2]) { appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); }
