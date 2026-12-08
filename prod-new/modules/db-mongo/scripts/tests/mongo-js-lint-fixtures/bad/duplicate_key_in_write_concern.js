db.items.insertOne({ a: 1 }, { writeConcern: { w: 1, w: "majority", wtimeout: 5000 } });
