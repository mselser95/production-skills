const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach(d => appdb.items.updateOne({ _id: d._id }, { $set: { a: 1 } }, { writeConcern: { w: "majority", wtimeout: 5000 } }));
