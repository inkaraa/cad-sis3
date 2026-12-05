"""POST /orders - accept an order, store it as PENDING and start the order workflow.

Returns 202 at once: the slow part (price, stock, payment) runs in Step Functions,
so the request never comes near the API Gateway 30-second limit.
Idempotent: the client sends its own orderId; the same orderId twice = one order.
"""
import base64
import json
import logging
import os
import re
import uuid
from datetime import datetime, timezone
from decimal import Decimal

import boto3
from botocore.exceptions import ClientError

log = logging.getLogger()
log.setLevel(logging.INFO)

# Clients are created once per execution environment and reused by warm invocations.
ddb = boto3.client("dynamodb")
sfn = boto3.client("stepfunctions")
TABLE = os.environ["ORDERS_TABLE"]
STATE_MACHINE = os.environ["STATE_MACHINE_ARN"]

ID_RE = re.compile(r"^[A-Za-z0-9-]{8,64}$")      # also valid as a Step Functions execution name
ITEM_RE = re.compile(r"^[a-z][a-z0-9-]{1,39}$")


def respond(code, body):
    return {"statusCode": code, "headers": {"Content-Type": "application/json"}, "body": json.dumps(body)}


def parse(event):
    raw = event.get("body") or ""
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode("utf-8")
    # parse_float=Decimal: boto3 refuses Python floats for DynamoDB (week 7, slide 9)
    return json.loads(raw, parse_float=Decimal)


def start_workflow(order):
    """Execution name = orderId, so a second start for the same order cannot create a second run."""
    try:
        sfn.start_execution(
            stateMachineArn=STATE_MACHINE,
            name=order["orderId"],
            input=json.dumps({"orderId": order["orderId"], "item": order["item"], "qty": order["qty"]}),
        )
    except sfn.exceptions.ExecutionAlreadyExists:
        pass  # the workflow for this order already ran - nothing to do


def handler(event, context):
    request_id = event.get("requestContext", {}).get("requestId")
    try:
        body = parse(event)
    except (ValueError, UnicodeDecodeError):
        log.warning("order_rejected", extra={"reason": "InvalidJson", "requestId": request_id})
        return respond(400, {"error": "body must be JSON"})
    if not isinstance(body, dict):
        return respond(400, {"error": "body must be a JSON object"})

    order_id = body.get("orderId") or str(uuid.uuid4())
    item = body.get("item")
    qty = body.get("qty")
    problems = []
    if not isinstance(order_id, str) or not ID_RE.match(order_id):
        problems.append("orderId: 8-64 letters, digits or '-'")
    if not isinstance(item, str) or not ITEM_RE.match(item):
        problems.append("item: lowercase name, e.g. coffee")
    if isinstance(qty, bool) or not isinstance(qty, int) or not 1 <= qty <= 20:
        problems.append("qty: whole number 1-20")
    if problems:
        log.warning("order_rejected", extra={"reason": "ValidationError", "requestId": request_id})
        return respond(400, {"error": "invalid order", "details": problems})

    order = {"orderId": order_id, "item": item, "qty": qty}
    try:
        ddb.put_item(
            TableName=TABLE,
            Item={
                "orderId": {"S": order_id},
                "status": {"S": "PENDING"},
                "item": {"S": item},
                "qty": {"N": str(qty)},
                "createdAt": {"S": datetime.now(timezone.utc).isoformat(timespec="seconds")},
            },
            ConditionExpression="attribute_not_exists(orderId)",
        )
    except ClientError as e:
        if e.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        # Same orderId again (client retry, double click): return the existing order, create nothing.
        existing = ddb.get_item(TableName=TABLE, Key={"orderId": {"S": order_id}}, ConsistentRead=True)["Item"]
        stored = {"orderId": order_id, "item": existing["item"]["S"], "qty": int(existing["qty"]["N"])}
        if existing["status"]["S"] == "PENDING":
            start_workflow(stored)  # covers a crash between the write and the first start
        log.info("order_duplicate", extra={"orderId": order_id, "status": existing["status"]["S"]})
        return respond(200, {"orderId": order_id, "status": existing["status"]["S"], "duplicate": True})

    start_workflow(order)
    log.info("order_accepted", extra={"orderId": order_id, "item": item, "qty": qty, "requestId": request_id})
    return respond(202, {"orderId": order_id, "status": "PENDING"})
