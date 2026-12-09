// ddl-lint: allow WRITE-WITHOUT-CONCERN the statement below writes nothing
db.getSiblingDB("app").items.find({ a: 1 }).toArray();
