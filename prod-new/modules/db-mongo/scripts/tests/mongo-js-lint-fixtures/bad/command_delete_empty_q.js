db.runCommand({ delete: "items", deletes: [{ q: {}, limit: 0 }], writeConcern: {w: "majority", wtimeout: 5000} });
