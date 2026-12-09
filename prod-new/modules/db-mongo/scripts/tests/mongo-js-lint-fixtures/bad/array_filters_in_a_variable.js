const appdb = db.getSiblingDB("app");
const af = [{ "x.a": 1 }];
appdb.items.updateMany({ a: 1 }, { $set: { "x.$[x].b": 1 } }, { arrayFilters: af, writeConcern: { w: "majority", wtimeout: 5000 } });
