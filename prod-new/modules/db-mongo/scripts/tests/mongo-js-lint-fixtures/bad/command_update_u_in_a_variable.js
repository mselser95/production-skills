const appdb = db.getSiblingDB("app");
const u = { $set: { a: 1 } };
appdb.runCommand({ update: "items", updates: [{ q: { a: 1 }, u: u }], writeConcern: { w: "majority", wtimeout: 5000 } });
