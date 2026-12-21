# Checkout address validation

Our own address-validation service (stateless, same region as the checkout) is called while a shopper is at checkout.
- The shopper cannot place the order until the result is back; a failed validation must show an error on the same page.
- Peak: 900 validations per minute during a flash sale; average 120 per minute.
- Service p99 latency is 80 ms; the checkout waits at most 2 s for an answer.
- Team: 6 engineers. We run PostgreSQL today and no broker.
