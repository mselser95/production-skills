const appdb = db.getSiblingDB("app");
appdb.items.aggregate([{ $match: { a: 1 } }], { out: "copy" });
