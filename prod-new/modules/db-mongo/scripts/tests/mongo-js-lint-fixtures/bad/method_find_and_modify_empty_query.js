db.items.findAndModify({ query: {}, remove: true, writeConcern: {w: "majority", wtimeout: 5000} });
