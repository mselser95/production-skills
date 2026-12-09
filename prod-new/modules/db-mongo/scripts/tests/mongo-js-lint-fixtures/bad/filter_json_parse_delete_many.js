db.items.deleteMany(JSON.parse("{}"), {writeConcern: {w: "majority", wtimeout: 5000}});
