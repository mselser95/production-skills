db.items.deleteMany({ $or: [{}, { a: 1 }] }, {writeConcern: {w: "majority", wtimeout: 5000}});
