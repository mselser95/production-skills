db.getSiblingDB("app").items.deleteMany({ _id: { $exists: true } }, { writeConcern: { w: "majority", wtimeout: 5000 } });
