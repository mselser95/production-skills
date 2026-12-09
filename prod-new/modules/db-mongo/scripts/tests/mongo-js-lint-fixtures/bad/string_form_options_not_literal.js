const appdb = db.getSiblingDB("app");
const o = { deletes: [{ q: {}, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } };
appdb.items.runCommand("delete", o);
