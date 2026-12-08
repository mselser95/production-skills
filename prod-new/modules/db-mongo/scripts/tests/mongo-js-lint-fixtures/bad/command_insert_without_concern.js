db.getSiblingDB("app").runCommand({ insert: "items", documents: [{ a: 1 }] });
