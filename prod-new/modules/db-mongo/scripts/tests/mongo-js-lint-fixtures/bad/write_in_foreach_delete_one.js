const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach(d => appdb.items.deleteOne({ _id: d._id }, { writeConcern: { w: "majority", wtimeout: 5000 } }));
