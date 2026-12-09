const appdb = db.getSiblingDB("app");
appdb.createCollection("c", { validator: DECLARED.schemas });
