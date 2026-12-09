const appdb = db.getSiblingDB("app");
const cur = appdb.items.find({});
while (cur.hasNext()) { appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }); }
