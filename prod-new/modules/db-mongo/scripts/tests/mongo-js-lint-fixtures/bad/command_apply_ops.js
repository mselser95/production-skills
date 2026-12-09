db.adminCommand({ applyOps: [{ op: "d", ns: "app.items", o: { _id: 1 } }] });
