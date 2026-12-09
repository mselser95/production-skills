const appdb = db.getSiblingDB("app");
const d = [{ a: 1 }];
appdb.runCommand({ create: "c", validator: d });
