db.items.deleteMany(DECLARED.indexes.items[0].key, {writeConcern: {w: "majority", wtimeout: 5000}});
