def save(db, inv):
    db.execute('insert into invoices(cust_ref, total) values (%s,%s)', inv.cust, inv.total)
