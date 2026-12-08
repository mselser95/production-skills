db.runCommand({ cloneCollectionAsCapped: "items", toCollection: "x", size: 1 });
