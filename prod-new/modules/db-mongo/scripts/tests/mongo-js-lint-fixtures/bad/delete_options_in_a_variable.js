const appdb = db.getSiblingDB("app");
const o = { writeConcern: { w: "majority", wtimeout: 5000 } };
appdb.items.deleteMany({ a: 1 }, o);
