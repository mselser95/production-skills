const appdb = db.getSiblingDB("app");
appdb.items.runCommand("findAndModify", { query: {}, remove: true, writeConcern: { w: "majority", wtimeout: 5000 } });
