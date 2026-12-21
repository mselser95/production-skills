def monthly(db, month):
    return db.query('select * from orders where month=%s', month)
