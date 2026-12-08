db.items.bulkWrite([{ insertOne: { document: { a: 1 } }, deleteMany: { filter: { b: 1 } } }], {writeConcern: {w: "majority", wtimeout: 5000}});
