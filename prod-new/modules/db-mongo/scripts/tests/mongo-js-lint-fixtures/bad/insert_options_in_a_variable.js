const appdb = db.getSiblingDB("app");
const o = { writeConcern: { w: "majority", wtimeout: 5000 } };
appdb.items.insertOne({ a: 1 }, o);
