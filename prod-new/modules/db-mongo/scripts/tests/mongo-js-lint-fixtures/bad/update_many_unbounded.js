db.getSiblingDB("app").items.updateMany({}, { $set: { x: 1 } }, { writeConcern: { w: "majority" } });
