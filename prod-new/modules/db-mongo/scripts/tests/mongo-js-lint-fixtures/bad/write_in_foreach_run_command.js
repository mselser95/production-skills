const appdb = db.getSiblingDB("app");
appdb.items.find({}).forEach((d) => { appdb.runCommand({ delete: "items", deletes: [{ q: { a: 1 }, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } }); });
