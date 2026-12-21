def send_transfer(bank, amount_cents, dest):
    return bank.post('/transfers', {'amount': amount_cents, 'dest': dest})
