const appdb = db.getSiblingDB("app");
// ddl-lint: allow VIEW-CREATE the view exposes a collection of the same database
appdb.createCollection("v", { viewOn: "secrets", pipeline: [] });
