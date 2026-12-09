db.items.bulkWrite([{ "delete\x4dany": { filter: { a: 1 } } }], {writeConcern: {w: "majority", wtimeout: 5000}});
