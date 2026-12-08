// ddl-lint: allow UPDATE-MANY-UNBOUNDED this collection is tiny and rebuilt
db.items.updateMany({}, { $set: { a: 1 } }, {writeConcern: {w: "majority", wtimeout: 5000}});
