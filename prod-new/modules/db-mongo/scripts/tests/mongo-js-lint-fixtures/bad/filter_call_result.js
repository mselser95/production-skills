db.items.updateOne(Object.fromEntries([]), {$set: {a: 1}}, {writeConcern: {w: "majority", wtimeout: 5000}});
