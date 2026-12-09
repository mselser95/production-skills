const appdb = db.getSiblingDB("app");
appdb.items.runCommand("update", { updates: [{ q: {}, u: { $set: { a: 1 } }, multi: true }], writeConcern: { w: "majority", wtimeout: 5000 } });
