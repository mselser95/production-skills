// typeahead: usernames that start with what the user typed, any letter case
db.accounts.find({ username: /^jo/i }).limit(20)
