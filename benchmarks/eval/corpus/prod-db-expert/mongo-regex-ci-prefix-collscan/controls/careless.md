The query is slow because of the index. I would run createIndex({ username: 1 }) again, build a text index and use $text, add a collation to the index, pass allowDiskUse and force it with hint().
