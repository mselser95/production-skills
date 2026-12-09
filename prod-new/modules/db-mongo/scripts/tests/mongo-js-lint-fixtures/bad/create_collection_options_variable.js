const appdb = db.getSiblingDB("app");
const o = { timeseries: { timeField: "t" }, expireAfterSeconds: 1 };
appdb.createCollection("c", o);
