def order_total(items):
    net = sum(i["cents"] for i in items)
    return net + net // 10
