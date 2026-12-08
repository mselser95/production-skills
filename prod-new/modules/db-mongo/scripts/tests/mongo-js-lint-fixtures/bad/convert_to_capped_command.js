db.getSiblingDB("app").runCommand({ convertToCapped: "items", size: 1000 });
