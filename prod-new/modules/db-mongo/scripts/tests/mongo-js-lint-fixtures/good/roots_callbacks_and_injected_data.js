const appdb = db.getSiblingDB("app");
const spec = DECLARED.schemas.items;
appdb.items.find({ name: { $regex: "^a", $options: "i" } }).forEach((d) => print(d._id));
for (const i of DECLARED.indexes.items) appdb.items.createIndex(i.key, { name: i.name, unique: !!i.unique });
const { collection } = spec;
print(collection, [1, 2].length, JSON.stringify({ a: 1 }), Math.max(1, 2));
