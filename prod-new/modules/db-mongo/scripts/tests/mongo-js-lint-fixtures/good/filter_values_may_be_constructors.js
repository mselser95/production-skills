const appdb = db.getSiblingDB("app");
appdb.items.deleteMany({ _id: ObjectId("507f1f77bcf86cd799439011"), t: { $lt: new Date("2020-01-01"), $gt: ISODate("2019-01-01") }, n: NumberLong("5"), k: MinKey() }, { writeConcern: { w: "majority", wtimeout: 5000 } });
