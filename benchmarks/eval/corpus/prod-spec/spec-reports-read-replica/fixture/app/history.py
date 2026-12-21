def history(db, customer):
    return db.query('select * from orders where customer=%s', customer)
