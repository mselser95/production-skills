const appdb = db.getSiblingDB("app");
const first = appdb.items.find({ qty: 1 }).toArray()[0];
const half = (first ? 4 : 2) / 2;
const re = /a\/b/g;
print(half, re.test("a/b"), appdb.getCollectionNames()[0]);
