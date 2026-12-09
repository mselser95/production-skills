const appdb = db.getSiblingDB("app");
const k = 1;
appdb.items.bulkWrite([{ deleteMany: { filter: { a: k } } }], { writeConcern: { w: "majority", wtimeout: 5000 } });
