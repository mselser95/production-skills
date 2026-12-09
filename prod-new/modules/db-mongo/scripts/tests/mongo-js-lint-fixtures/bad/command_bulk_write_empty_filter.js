db.adminCommand({ bulkWrite: 1, ops: [{ delete: 0, filter: {} }], nsInfo: [{ ns: "app.items" }], writeConcern: {w: "majority", wtimeout: 5000} });
