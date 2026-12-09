db.runCommand({ update: "items", updates: [{ q: {}, u: {$set:{a:1}}, multi: true }], writeConcern: {w: "majority", wtimeout: 5000} });
