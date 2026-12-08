const appdb = db.getSiblingDB("app");
const items = appdb.items;
items.find({ qty: { $gt: 1 } }).toArray();
appdb.runCommand({ find: "items", filter: { qty: 1 } });
appdb.runCommand({ insert: "items", documents: [{ a: 1 }], writeConcern: { w: "majority", wtimeout: 5000 } });
appdb["items"]["countDocuments"]({});
items.aggregate([{ $match: { qty: 1 } }, { $group: { _id: "$qty", n: { $sum: 1 } } }]).toArray();
items.deleteMany({ qty: { $lt: 0 } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
// ddl-lint: allow DROP-COLLECTION this one is the scratch collection of the migration
appdb.scratch.drop();
