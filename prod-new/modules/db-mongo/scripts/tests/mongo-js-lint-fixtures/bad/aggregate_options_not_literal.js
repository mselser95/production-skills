const appdb = db.getSiblingDB("app");
const o = { out: "copy" };
appdb.items.aggregate([{ $match: { a: 1 } }], o);
