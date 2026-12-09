const appdb = db.getSiblingDB("app");
const k = 1;
appdb.items.deleteMany({ a: k }, { writeConcern: { w: "majority", wtimeout: 5000 } });
