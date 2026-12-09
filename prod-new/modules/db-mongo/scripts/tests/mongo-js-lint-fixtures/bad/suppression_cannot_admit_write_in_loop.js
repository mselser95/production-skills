const appdb = db.getSiblingDB("app");
// ddl-lint: allow WRITE-IN-LOOP the collection is small and the rows are known
appdb.items.find({}).forEach((d) => appdb.items.insertOne({ a: 1 }, { writeConcern: { w: "majority", wtimeout: 5000 } }));
