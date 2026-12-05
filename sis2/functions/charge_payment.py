"""Workflow step 3: fake payment provider.

Declines any order above PAYMENT_LIMIT (default 10,000 KZT), so the Catch and the
compensation (release stock) can be shown on purpose, e.g. 10 coffees = 15,000 KZT.
"""
import logging
import os

log = logging.getLogger()
log.setLevel(logging.INFO)

LIMIT = int(os.environ.get("PAYMENT_LIMIT", "10000"))


class PaymentDeclined(Exception):
    """Business error: never retried, caught by name in the state machine."""


def handler(event, context):
    total = int(event["total"])
    if total > LIMIT:
        log.warning("payment_declined", extra={"orderId": event["orderId"], "total": total, "limit": LIMIT})
        raise PaymentDeclined(f"total {total} KZT is above the card limit {LIMIT} KZT")
    # Payment id derived from the order id: a retried charge returns the same id (idempotent).
    payment_id = "pay-" + event["orderId"]
    log.info("payment_ok", extra={"orderId": event["orderId"], "total": total, "paymentId": payment_id})
    return {"status": "PAID", "paymentId": payment_id}
