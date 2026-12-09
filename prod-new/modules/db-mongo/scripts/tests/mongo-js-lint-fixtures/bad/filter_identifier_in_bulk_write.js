const f = { a: 1 };
db.items.bulkWrite([{ deleteMany: { filter: f } }], {writeConcern: {w: "majority", wtimeout: 5000}});
