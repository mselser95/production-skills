db.items.updateMany(JSON.parse("{}"), {$set: {a: 1}}, {writeConcern: {w: "majority", wtimeout: 5000}});
