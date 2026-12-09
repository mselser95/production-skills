const appdb = db.getSiblingDB("app");
for (const i of DECLARED.indexes.items) appdb.items.deleteMany({ name: i.name, key: { $exists: false } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
const spec = DECLARED.schemas.items;
appdb.items.deleteMany({ qty: { $lt: spec.collection } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
