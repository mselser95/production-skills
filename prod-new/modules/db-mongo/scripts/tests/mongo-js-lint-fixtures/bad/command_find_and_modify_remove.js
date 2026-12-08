db.runCommand({ findAndModify: "items", remove: true, writeConcern: {w: "majority", wtimeout: 5000} });
