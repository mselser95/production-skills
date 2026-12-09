const p = [];
db.runCommand({ aggregate: "items", pipeline: p, cursor: {} });
