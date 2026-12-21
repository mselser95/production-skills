def set_state(db, order, state):
    db.execute('update orders set state=%s where id=%s', state, order)
