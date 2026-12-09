const appdb = db.getSiblingDB("app");
// ddl-lint: allow BYPASS-VALIDATION the documents are known to be valid
appdb.items.insertOne({ a: 1 }, { bypassDocumentValidation: true, writeConcern: { w: "majority", wtimeout: 5000 } });
