db.getSiblingDB("app").runCommand({ collMod: "items", validator: { $jsonSchema: { bsonType: "object" } } });
