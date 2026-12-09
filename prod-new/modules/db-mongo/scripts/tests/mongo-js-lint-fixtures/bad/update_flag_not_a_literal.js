const appdb = db.getSiblingDB("app");
const f = true;
appdb.items.update({ a: 1 }, { $set: { b: 1 } }, { writeConcern: { w: "majority", wtimeout: 5000 } }, f);
