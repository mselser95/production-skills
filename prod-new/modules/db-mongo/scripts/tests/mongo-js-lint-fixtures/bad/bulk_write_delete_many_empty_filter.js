db.items.bulkWrite([{ deleteMany: { filter: {} } }], { writeConcern: { w: "majority", wtimeout: 5000 } });
