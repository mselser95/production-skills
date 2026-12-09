const appdb = db.getSiblingDB("app");
const ix = [];
appdb.runCommand({ createIndexes: "items", indexes: ix, writeConcern: { w: "majority", wtimeout: 5000 } });
