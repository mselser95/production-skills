const appdb = db.getSiblingDB("app");
for (const d of appdb.items.find({}).toArray()) appdb.items.deleteOne({ _id: d._id }, { writeConcern: { w: "majority", wtimeout: 5000 } });
