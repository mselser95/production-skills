db.getSiblingDB("app").items.deleteMany({}, { writeConcern: { w: "majority" } });
