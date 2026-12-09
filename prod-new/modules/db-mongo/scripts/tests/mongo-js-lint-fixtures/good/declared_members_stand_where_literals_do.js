const appdb = db.getSiblingDB("app");
for (const i of DECLARED.indexes.items) appdb.items.createIndex(i.key, i);
appdb.createCollection(DECLARED.schemas.items.collection, DECLARED.schemas.items);
