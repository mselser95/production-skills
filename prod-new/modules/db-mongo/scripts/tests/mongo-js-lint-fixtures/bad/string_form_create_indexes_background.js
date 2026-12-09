const appdb = db.getSiblingDB("app");
appdb.items.runCommand("createIndexes", { indexes: [{ key: { t: 1 }, name: "t", background: true }], writeConcern: { w: "majority", wtimeout: 5000 } });
