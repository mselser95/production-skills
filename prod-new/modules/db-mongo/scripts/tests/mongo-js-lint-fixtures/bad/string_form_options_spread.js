const appdb = db.getSiblingDB("app");
const o = {};
appdb.items.runCommand("delete", { ...o, writeConcern: { w: "majority", wtimeout: 5000 } });
