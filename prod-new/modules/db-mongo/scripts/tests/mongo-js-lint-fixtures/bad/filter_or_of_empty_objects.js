db.items.deleteMany({ $or: [{}] }, {writeConcern: {w: "majority", wtimeout: 5000}});
