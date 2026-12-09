const appdb = db.getSiblingDB("app");
appdb.items.runCommand("mysteryCommand", { a: 1 });
