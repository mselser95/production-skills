// db.getSiblingDB("app").dropDatabase();
/* db.items.drop(); db.items.dropIndexes(); */
const a = "db.getSiblingDB('app').dropDatabase(); // x";
const b = 'db.items.updateMany({}, {}); eval("1")';
const c = `createUser ${1 + 1} dropDatabase()`;
const re = /db\.drop\(\)/;
const q = "say \"db.getSiblingDB('app').dropDatabase()\" please";
print(q, a, b, c, re.test("x"));
