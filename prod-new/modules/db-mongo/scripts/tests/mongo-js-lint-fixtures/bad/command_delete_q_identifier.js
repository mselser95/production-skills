const q = { a: 1 };
db.runCommand({ delete: "items", deletes: [{ q: q, limit: 0 }], writeConcern: {w: "majority", wtimeout: 5000} });
