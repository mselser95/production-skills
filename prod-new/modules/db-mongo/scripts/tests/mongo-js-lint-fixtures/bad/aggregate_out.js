db.getSiblingDB("app").items.aggregate([{ $match: { qty: 1 } }, { $out: "items_copy" }]);
