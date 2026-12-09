db.items.deleteMany({ a: {} }, {writeConcern: {w: "majority", wtimeout: 5000}});
