const appdb = db.getSiblingDB("app");
appdb.items.runCommand("aggregate", { pipeline: [{ $out: "copy" }], cursor: {} });
