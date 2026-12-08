// every safe form
const appdb = db.getSiblingDB("app");
if (appdb.getCollectionInfos({ name: "things" }).length === 0) appdb.createCollection("things", { validator: { qty: { $gte: 0 } }, validationLevel: "moderate", validationAction: "warn" });
appdb.things.createIndex({ a: 1 }, { name: "a_1" });
appdb.runCommand({ collMod: "things", validator: { qty: { $gte: 0 } }, validationAction: "warn" });
appdb.runCommand({ collMod: "things", validator: { qty: { $gte: 0 } }, validationLevel: "moderate" });
appdb.things.updateMany({ qty: { $lt: 0 } }, { $set: { qty: 0 } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
appdb.things.insertOne({ a: 1 }, { writeConcern: { w: "majority", j: true, wtimeout: 5000 } });
appdb.things.dropIndex("old_unused_idx");
// ddl-lint: allow WRITE-WITHOUT-CONCERN the scratch collection is written by this migration only
appdb.scratch.insertOne({ a: 1 });
