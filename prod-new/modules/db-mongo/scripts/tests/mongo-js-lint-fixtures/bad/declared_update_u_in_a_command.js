const appdb = db.getSiblingDB("app");
appdb.runCommand({ update: "items", updates: [{ q: { a: 1 }, u: DECLARED.schemas.items }], writeConcern: { w: "majority", wtimeout: 5000 } });
