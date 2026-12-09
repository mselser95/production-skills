const appdb = db.getSiblingDB("app");
appdb.runCommand({ insert: "items", documents: [{ a: 1 }], mystery: 1, writeConcern: { w: "majority", wtimeout: 5000 } });
