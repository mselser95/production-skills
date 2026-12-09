const appdb = db.getSiblingDB("app");
const o = { writeConcern: { w: "majority", wtimeout: 5000 } };
appdb.items.updateMany({ a: 1 }, { $set: { b: 1 } }, o);
