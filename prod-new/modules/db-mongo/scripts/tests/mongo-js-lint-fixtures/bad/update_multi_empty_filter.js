db.getSiblingDB("app").items.update({}, { $set: { a: 1 } }, { multi: true, writeConcern: { w: "majority" } });
