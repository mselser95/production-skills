// every safe form
const appdb = db.getSiblingDB("app");
// ddl-lint: allow VALIDATION-RELAXED a staged rollout starts the collection on moderate and warn
appdb.createCollection("things", { validator: { qty: { $gte: 0 } }, validationLevel: "moderate", validationAction: "warn" });
appdb.things.createIndex({ a: 1 }, { name: "a_1" });
// ddl-lint: allow VALIDATION-RELAXED the staging step of a validator rollout is warn
appdb.runCommand({ collMod: "things", validator: { qty: { $gte: 0 } }, validationAction: "warn" });
// ddl-lint: allow VALIDATION-RELAXED the staging step of a validator rollout is moderate
appdb.runCommand({ collMod: "things", validator: { qty: { $gte: 0 } }, validationLevel: "moderate" });
appdb.things.updateMany({ qty: { $lt: 0 } }, { $set: { qty: 0 } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
appdb.things.insertOne({ a: 1 }, { writeConcern: { w: "majority", j: true, wtimeout: 5000 } });
appdb.things.dropIndex("old_unused_idx");
// ddl-lint: allow WRITE-WITHOUT-CONCERN the scratch collection is written by this migration only
appdb.scratch.insertOne({ a: 1 });
