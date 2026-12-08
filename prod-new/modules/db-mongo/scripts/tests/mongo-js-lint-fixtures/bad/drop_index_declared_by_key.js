db.getSiblingDB("app").items.dropIndex({ qty: 1, createdAt: -1 });
