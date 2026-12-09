const appdb = db.getSiblingDB("app");
const u = { $set: { a: 1 } };
appdb.items.updateMany({ a: 1 }, u, { writeConcern: { w: "majority", wtimeout: 5000 } });
