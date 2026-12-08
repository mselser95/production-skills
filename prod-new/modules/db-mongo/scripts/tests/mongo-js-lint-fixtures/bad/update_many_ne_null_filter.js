db.getSiblingDB("app").items.updateMany({ _id: { $ne: null } }, { $set: { x: 1 } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
