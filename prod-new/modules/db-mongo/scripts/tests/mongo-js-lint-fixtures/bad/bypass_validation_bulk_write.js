const appdb = db.getSiblingDB("app");
appdb.items.bulkWrite([{ insertOne: { document: { a: 1 } } }], { bypassDocumentValidation: true, writeConcern: { w: "majority", wtimeout: 5000 } });
