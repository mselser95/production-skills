const appdb = db.getSiblingDB("app");
const k = 1;
appdb.items.deleteMany({ a: { $in: [k, 2] } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
