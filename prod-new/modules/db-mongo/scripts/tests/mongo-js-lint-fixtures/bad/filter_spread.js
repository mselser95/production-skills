const x = { a: 1 };
db.items.deleteMany({ ...x }, {writeConcern: {w: "majority", wtimeout: 5000}});
