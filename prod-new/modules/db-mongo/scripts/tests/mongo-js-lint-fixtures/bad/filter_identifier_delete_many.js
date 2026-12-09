const f = {};
db.items.deleteMany(f, {writeConcern: {w: "majority", wtimeout: 5000}});
