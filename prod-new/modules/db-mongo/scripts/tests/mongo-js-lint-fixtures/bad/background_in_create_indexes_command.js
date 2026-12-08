db.getSiblingDB("app").runCommand({ createIndexes: "items", indexes: [{ key: { a: 1 }, name: "a_1", background: false }] });
