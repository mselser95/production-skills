const appdb = db.getSiblingDB("app");
const p = [];
appdb.items.runCommand("aggregate", { pipeline: p, cursor: {} });
