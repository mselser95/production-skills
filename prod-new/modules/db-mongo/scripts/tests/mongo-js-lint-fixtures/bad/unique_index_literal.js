db.getSiblingDB("app").items.createIndex({ sku: 1 }, { name: "sku_u", unique: true });
