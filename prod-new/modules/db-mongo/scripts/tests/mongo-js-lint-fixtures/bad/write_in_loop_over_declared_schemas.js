const appdb = db.getSiblingDB("app");
for (const s of DECLARED.schemas) appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } });
