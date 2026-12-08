db.getSiblingDB("app").items.find({ $where: "this.qty > 1" });
