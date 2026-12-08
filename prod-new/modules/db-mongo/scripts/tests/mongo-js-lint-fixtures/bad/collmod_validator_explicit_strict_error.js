db.getSiblingDB("app").runCommand({ collMod: "items", validator: { qty: { $gte: 0 } }, validationLevel: "strict", validationAction: "error" });
