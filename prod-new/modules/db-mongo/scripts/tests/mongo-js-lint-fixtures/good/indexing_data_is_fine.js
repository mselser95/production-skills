const appdb = db.getSiblingDB("app");
const first = appdb.items.find({ qty: 1 }).toArray()[0];
const half = (first ? 4 : 2) / 2;
const third = half / 3 / 1;
print(half, third, appdb.getCollectionNames()[0]);
