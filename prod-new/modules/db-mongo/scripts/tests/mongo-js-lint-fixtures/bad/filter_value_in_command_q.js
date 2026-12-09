const appdb = db.getSiblingDB("app");
const k = 1;
appdb.runCommand({ delete: "items", deletes: [{ q: { a: k }, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } });
