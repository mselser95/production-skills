const appdb = db.getSiblingDB("app");
appdb.items.find({ qty: { $gt: 1 } }).toArray();
const update = 1;
const remove = 2;
const drop = 3;
print(update + remove + drop);
