const appdb = db.getSiblingDB("app");
appdb.runCommand({ insert: "items", documents: [{ a: 1 }], bypassDocumentValidation: true, writeConcern: { w: "majority", wtimeout: 5000 } });
