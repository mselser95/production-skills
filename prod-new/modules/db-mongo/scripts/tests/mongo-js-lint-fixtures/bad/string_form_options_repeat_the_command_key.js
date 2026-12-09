const appdb = db.getSiblingDB("app");
appdb.items.runCommand("delete", { delete: "other", deletes: [{ q: { a: 1 }, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } });
