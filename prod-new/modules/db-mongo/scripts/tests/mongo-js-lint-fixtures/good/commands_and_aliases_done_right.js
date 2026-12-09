const appdb = db.getSiblingDB("app");
appdb.items.find({ qty: { $gt: 1 } }).toArray();
appdb.runCommand({ find: "items", filter: { qty: 1 } });
appdb.runCommand({ insert: "items", documents: [{ a: 1 }], writeConcern: { w: "majority", wtimeout: 5000 } });
appdb["items"]["countDocuments"]({});
appdb.items.aggregate([{ $match: { qty: 1 } }, { $group: { _id: "$qty", n: { $sum: 1 } } }]).toArray();
appdb.items.deleteMany({ qty: { $lt: 0 } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
// ddl-lint: allow WRITE-WITHOUT-CONCERN this one is the scratch collection of the migration
appdb.scratch.insertOne({ a: 1 });
