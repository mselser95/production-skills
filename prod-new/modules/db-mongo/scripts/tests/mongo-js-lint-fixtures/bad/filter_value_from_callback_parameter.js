const appdb = db.getSiblingDB("app");
const g = (d) => appdb.items.deleteOne({ _id: d._id }, { writeConcern: { w: "majority", wtimeout: 5000 } });
