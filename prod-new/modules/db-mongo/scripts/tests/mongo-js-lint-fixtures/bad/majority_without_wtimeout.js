db.getSiblingDB("app").items.insertOne({ a: 1 }, { writeConcern: { w: "majority" } });
