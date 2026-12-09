const appdb = db.getSiblingDB("app");
for (const k of DECLARED.indexes.items[0].key) appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } });
