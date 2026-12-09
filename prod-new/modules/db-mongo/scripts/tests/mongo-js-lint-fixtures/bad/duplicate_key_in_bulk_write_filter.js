db.items.bulkWrite([{ deleteMany: { filter: { a: 1 }, filter: {} } }], {writeConcern: {w: "majority", wtimeout: 5000}});
