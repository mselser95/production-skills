const ops = [];
db.items.bulkWrite(ops, { writeConcern: { w: "majority", wtimeout: 5000 } });
