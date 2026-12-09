const appdb = db.getSiblingDB("app");
const c = appdb.getMongo();
print(c.host);
