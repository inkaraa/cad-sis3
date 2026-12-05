import json
import logging
import os
import time

import boto3
from botocore.exceptions import ClientError

# SIS 4: X-Ray. patch_all() makes every boto3 call (DynamoDB here) a subsegment of the trace.
# The library is installed next to this file by the pipeline (consumer/requirements.txt).
try:
    from aws_xray_sdk.core import patch_all

    patch_all()
except ImportError:  # local runs / unit checks without the library
    pass

# Lambda is configured with LogFormat JSON, so every logger call becomes one JSON object
# and the "extra" fields become searchable keys in Logs Insights.
log = logging.getLogger()
log.setLevel(logging.INFO)

# Client is created outside the handler so connections are reused between warm invocations.
ddb = boto3.client("dynamodb")
TABLE = os.environ["TABLE"]
ENV = os.environ.get("APP_ENV", "dev")
NAMESPACE = "CourseProject/Orders"


def emit_metrics(values, units):
    """Embedded Metric Format: one JSON line on stdout becomes CloudWatch metrics.

    Only one dimension (Env): orderId / correlationId stay as plain fields, never dimensions,
    because unbounded dimension values = unbounded cost (week 13, slide on cardinality).
    """
    print(json.dumps({
        "_aws": {
            "Timestamp": int(time.time() * 1000),
            "CloudWatchMetrics": [{
                "Namespace": NAMESPACE,
                "Dimensions": [["Env"]],
                "Metrics": [{"Name": k, "Unit": units[k]} for k in values],
            }],
        },
        "Env": ENV,
        **values,
    }))


def correlation_id(record, body):
    attr = (record.get("messageAttributes") or {}).get("correlationId") or {}
    return attr.get("stringValue") or (body or {}).get("correlationId") or record["messageId"]


def lambda_handler(event, context):
    """SQS consumer. Idempotent: the same orderId is processed only once.

    Returns {"batchItemFailures": [...]} so that only the failed messages
    are retried (requires "Report batch item failures" on the SQS trigger).
    """
    failed = []
    processed = duplicates = errors = 0

    for r in event["Records"]:
        body = None
        try:
            body = json.loads(r["body"])
            cid = correlation_id(r, body)
            order_id = body["orderId"]

            # Test hook for the failure case: this message always fails,
            # is redelivered, and after maxReceiveCount (5) lands in the DLQ.
            if "poison" in order_id:
                raise ValueError("poison message")

            try:
                # Conditional write = idempotency check.
                ddb.put_item(
                    TableName=TABLE,
                    Item={"pk": {"S": order_id}, "total": {"N": str(body.get("total", 0))},
                          "correlationId": {"S": cid}},
                    ConditionExpression="attribute_not_exists(pk)",
                )
                processed += 1
                latency = None
                if isinstance(body.get("acceptedAt"), (int, float)):
                    latency = int(time.time() * 1000 - body["acceptedAt"])
                    emit_metrics({"OrderLatencyMs": latency}, {"OrderLatencyMs": "Milliseconds"})
                log.info("order_processed", extra={"orderId": order_id, "correlationId": cid,
                                                   "endToEndMs": latency,
                                                   "receiveCount": int(r["attributes"].get("ApproximateReceiveCount", 1))})
            except ClientError as e:
                if e.response["Error"]["Code"] == "ConditionalCheckFailedException":
                    duplicates += 1  # duplicate delivery: already processed, treat as success
                    log.warning("order_duplicate_skipped", extra={"orderId": order_id, "correlationId": cid})
                else:
                    raise

        except Exception as e:
            errors += 1
            log.error("order_failed", extra={
                "orderId": (body or {}).get("orderId") if isinstance(body, dict) else None,
                "correlationId": correlation_id(r, body if isinstance(body, dict) else None),
                "failureType": type(e).__name__,
                "receiveCount": int(r["attributes"].get("ApproximateReceiveCount", 1)),
                "messageId": r["messageId"],
            })
            failed.append({"itemIdentifier": r["messageId"]})

    emit_metrics({"OrdersProcessed": processed, "OrdersDuplicate": duplicates, "OrdersFailed": errors},
                 {"OrdersProcessed": "Count", "OrdersDuplicate": "Count", "OrdersFailed": "Count"})
    return {"batchItemFailures": failed}
