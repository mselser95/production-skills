db.runCommand({ findandmodify: "items", query: {}, remove: true, writeConcern: {w: "majority", wtimeout: 5000} });
