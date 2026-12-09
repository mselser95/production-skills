const appdb = db.getSiblingDB("app");
appdb.items.findOneAndUpdate({ a: 1 }, { $set: { b: 1 } }, { bypassDocumentValidation: true, writeConcern: { w: "majority", wtimeout: 5000 } });
