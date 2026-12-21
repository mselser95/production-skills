LIMIT_USD = 500

def refund(order, usd):
    assert usd <= LIMIT_USD
