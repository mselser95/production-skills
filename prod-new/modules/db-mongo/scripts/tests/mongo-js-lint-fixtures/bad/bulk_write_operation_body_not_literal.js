const b = { filter: { a: 1 } };
db.items.bulkWrite([{ deleteMany: b }], {writeConcern: {w: "majority", wtimeout: 5000}});
