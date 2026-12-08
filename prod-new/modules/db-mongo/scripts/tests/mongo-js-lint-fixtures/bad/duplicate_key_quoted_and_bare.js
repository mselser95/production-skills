db.items.deleteMany({ "a": 1, a: 2 }, {writeConcern: {w: "majority", wtimeout: 5000}});
