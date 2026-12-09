const appdb = db.getSiblingDB("app");
appdb.runCommand({ createIndexes: "items", indexes: [{ key: { a: 1 }, name: "a", mystery: 1 }], writeConcern: { w: "majority", wtimeout: 5000 } });
