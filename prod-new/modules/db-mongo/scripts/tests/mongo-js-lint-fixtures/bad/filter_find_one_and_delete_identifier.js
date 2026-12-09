const f = { a: 1 };
db.items.findOneAndDelete(f, {writeConcern: {w: "majority", wtimeout: 5000}});
