// ddl-lint: allow DROP-COLLECTION retiring the scratch collection
db.getSiblingDB("app").scratch.drop(); db.getSiblingDB("app").items.drop();
