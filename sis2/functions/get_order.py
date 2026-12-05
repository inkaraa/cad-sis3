"""GET /orders/{id} - status of one order (the page polls this after POST returned 202)."""
import json
import logging
import os
import re

import boto3

log = logging.getLogger()
log.setLevel(logging.INFO)

ddb = boto3.client("dynamodb")
TABLE = os.environ["ORDERS_TABLE"]
ID_RE = re.compile(r"^[A-Za-z0-9-]{8,64}$")
FIELDS = ("status", "item", "qty", "total", "reason", "paymentId", "createdAt")


def respond(code, body):
    return {"statusCode": code, "headers": {"Content-Type": "application/json"}, "body": json.dumps(body)}


def handler(event, context):
    order_id = (event.get("pathParameters") or {}).get("id", "")
    if not ID_RE.match(order_id):
        return respond(400, {"error": "invalid order id"})
    item = ddb.get_item(TableName=TABLE, Key={"orderId": {"S": order_id}}).get("Item")
    if not item:
        log.info("order_not_found", extra={"orderId": order_id})
        return respond(404, {"error": "order not found"})
    out = {"orderId": order_id}
    for f in FIELDS:
        if f in item:
            v = item[f]
            out[f] = int(v["N"]) if "N" in v else v["S"]
    return respond(200, out)
