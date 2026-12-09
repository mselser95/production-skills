let z = 1;
z &&= db.getSiblingDB("admin");
z.dropDatabase();
