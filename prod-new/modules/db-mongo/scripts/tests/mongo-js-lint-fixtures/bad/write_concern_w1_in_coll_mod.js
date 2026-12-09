const appdb = db.getSiblingDB("app");
appdb.runCommand({ collMod: "items", validator: { a: 1 }, validationLevel: "strict", validationAction: "error", writeConcern: { w: 1 } });
