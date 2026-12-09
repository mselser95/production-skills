const appdb = db.getSiblingDB("app");
appdb.items.runCommand("delete", { deletes: [{ q: {}, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } });
