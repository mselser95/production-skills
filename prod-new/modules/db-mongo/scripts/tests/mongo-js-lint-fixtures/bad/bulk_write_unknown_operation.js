db.items.bulkWrite([{ dropEverything: {} }], { writeConcern: { w: "majority", wtimeout: 5000 } });
