db.getSiblingDB("app").items.aggregate([{ $match: { qty: 1 } }, { $merge: { into: "items_copy" } }]);
