db.adminCommand("delete", { deletes: [{ q: {}, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } });
