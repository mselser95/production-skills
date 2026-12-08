db.getSiblingDB("app").runCommand({ dropIndexes: "items", index: "sku_1" });
