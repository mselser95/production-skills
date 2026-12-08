const o = JSON.parse("{}");
db.runCommand({ collMod: "items", ...o });
