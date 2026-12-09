db.items.deleteOne({}, {writeConcern: {w: "majority", wtimeout: 5000}});
