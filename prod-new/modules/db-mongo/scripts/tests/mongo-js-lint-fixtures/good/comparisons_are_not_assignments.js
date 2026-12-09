print(1 <= 2, 2 >= 1, 1 == 1, 1 === 1, 1 != 2, 1 !== 2, 1 + +1, 2 - -2);
const f = (a) => a;
print([1].map(f).length);
db.runCommand({ delete: "items", deletes: [{ q: { a: 1 }, limit: 0 }], writeConcern: { w: "majority", wtimeout: 5000 } });
