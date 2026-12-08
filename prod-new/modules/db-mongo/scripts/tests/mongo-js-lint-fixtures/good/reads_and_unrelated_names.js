const appdb = db.getSiblingDB("app");
appdb.items.find({ qty: { $gt: 1 } }).toArray();
const update = (x) => x + 1;
function remove(x) { return x; }
update(1); remove(2);
const drop = 3; print(drop);
