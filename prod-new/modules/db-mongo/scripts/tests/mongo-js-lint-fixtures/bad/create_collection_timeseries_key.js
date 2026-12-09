const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { timeseries: { timeField: "t" } });
