const appdb = db.getSiblingDB("app");
for (const d of appdb.items.find({}).toArray()) { appdb.items.deleteOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); }
