"""Workflow step 1: check the item exists in the catalogue and compute the total (KZT)."""
import logging

log = logging.getLogger()
log.setLevel(logging.INFO)

# Prices in tenge. A real shop would read a catalogue table; a dict keeps the demo small.
PRICES = {"coffee": 1500, "tea": 900, "croissant": 1200}


class InvalidOrder(Exception):
    """Business error: Step Functions catches it by this name and marks the order REJECTED."""


def handler(event, context):
    item, qty = event["item"], int(event["qty"])
    if item not in PRICES:
        log.warning("price_unknown_item", extra={"orderId": event["orderId"], "item": item})
        raise InvalidOrder(f"unknown item: {item}")
    total = PRICES[item] * qty
    log.info("priced", extra={"orderId": event["orderId"], "total": total})
    return {**event, "qty": qty, "unitPrice": PRICES[item], "total": total}
