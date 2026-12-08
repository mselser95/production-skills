const x = JSON.parse("{}");
db.runCommand({ ...x, find: "items" });
