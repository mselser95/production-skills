db.items.bulkWrite([{ updateMany: { update: { $set: { a: 1 } } } }], { writeConcern: { w: "majority", wtimeout: 5000 } });
