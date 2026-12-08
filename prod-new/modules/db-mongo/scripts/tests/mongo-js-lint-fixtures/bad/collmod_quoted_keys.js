db.runCommand({ "collMod": "items", "validator": { "qty": { "$gte": 0 } } });
