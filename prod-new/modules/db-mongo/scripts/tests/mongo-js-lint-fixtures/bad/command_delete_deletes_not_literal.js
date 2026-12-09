const d = [];
db.runCommand({ delete: "items", deletes: d, writeConcern: {w: "majority", wtimeout: 5000} });
