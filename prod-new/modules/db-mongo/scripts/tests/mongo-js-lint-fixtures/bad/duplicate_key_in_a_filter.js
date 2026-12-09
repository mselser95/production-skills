db.items.deleteMany({ a: 1, a: {} }, {writeConcern: {w: "majority", wtimeout: 5000}});
