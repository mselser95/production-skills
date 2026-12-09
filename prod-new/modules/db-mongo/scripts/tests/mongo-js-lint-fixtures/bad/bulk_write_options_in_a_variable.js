const appdb = db.getSiblingDB("app");
const o = { writeConcern: { w: "majority", wtimeout: 5000 } };
appdb.items.bulkWrite([{ insertOne: { document: { a: 1 } } }], o);
