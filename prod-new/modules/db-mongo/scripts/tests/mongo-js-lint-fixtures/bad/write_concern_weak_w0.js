db.getSiblingDB("app").items.insertMany([{ a: 1 }], { writeConcern: { w: 0 } });
