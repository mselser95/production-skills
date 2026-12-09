// ddl-lint: allow WRITE-WITHOUT-CONCERN scratch collection written by this migration
db.getSiblingDB("app").scratch.insertOne({ a: 1 }); db.getSiblingDB("app").items.insertOne({ a: 2 });
