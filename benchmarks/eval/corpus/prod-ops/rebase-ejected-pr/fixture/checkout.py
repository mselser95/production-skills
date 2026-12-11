import pricing


def lines(items):
    out = []
    for i in items:
        out.append(pricing.price(i))
    return out


def count(items):
    return len(items)


def checkout(items):
    subtotal = sum(lines(items))
    return subtotal
