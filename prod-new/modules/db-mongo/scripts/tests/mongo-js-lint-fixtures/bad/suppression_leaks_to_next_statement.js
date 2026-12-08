db.getSiblingDB("app").staging.drop(); // ddl-lint: allow DROP-COLLECTION rebuilt every release
db.getSiblingDB("app").items.drop();
