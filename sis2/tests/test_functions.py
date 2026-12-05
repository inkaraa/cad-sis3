"""Local tests for the four functions (moto fakes DynamoDB and Step Functions).
Run:  python3 -m pytest sis2/tests -q
"""
import importlib
import json
import os
import sys

import boto3
import pytest
from moto import mock_aws

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "functions"))
os.environ.setdefault("AWS_DEFAULT_REGION", "eu-north-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "test")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "test")

DEFINITION = json.dumps({"StartAt": "Done", "States": {"Done": {"Type": "Succeed"}}})


@pytest.fixture
def aws():
    with mock_aws():
        ddb = boto3.client("dynamodb")
        ddb.create_table(TableName="orders", BillingMode="PAY_PER_REQUEST",
                         AttributeDefinitions=[{"AttributeName": "orderId", "AttributeType": "S"}],
                         KeySchema=[{"AttributeName": "orderId", "KeyType": "HASH"}])
        iam = boto3.client("iam")
        role = iam.create_role(RoleName="sfn", AssumeRolePolicyDocument="{}")["Role"]["Arn"]
        sm = boto3.client("stepfunctions").create_state_machine(
            name="wf", definition=DEFINITION, roleArn=role)["stateMachineArn"]
        os.environ["ORDERS_TABLE"] = "orders"
        os.environ["STATE_MACHINE_ARN"] = sm
        create = importlib.reload(importlib.import_module("create_order"))
        get = importlib.reload(importlib.import_module("get_order"))
        yield create, get, ddb, sm


def post(create, body, raw=False):
    r = create.handler({"body": body if raw else json.dumps(body)}, None)
    return r["statusCode"], json.loads(r["body"])


def test_valid_order_is_accepted_and_starts_one_workflow(aws):
    create, get, ddb, sm = aws
    code, body = post(create, {"orderId": "order-0001", "item": "coffee", "qty": 2})
    assert (code, body["status"]) == (202, "PENDING")
    runs = boto3.client("stepfunctions").list_executions(stateMachineArn=sm)["executions"]
    assert [r["name"] for r in runs] == ["order-0001"]
    r = get.handler({"pathParameters": {"id": "order-0001"}}, None)
    assert json.loads(r["body"])["status"] == "PENDING"


def test_same_order_id_twice_is_one_order(aws):
    create, get, ddb, sm = aws
    post(create, {"orderId": "order-0002", "item": "tea", "qty": 1})
    code, body = post(create, {"orderId": "order-0002", "item": "tea", "qty": 1})
    assert code == 200 and body["duplicate"] is True
    assert ddb.scan(TableName="orders")["Count"] == 1
    runs = boto3.client("stepfunctions").list_executions(stateMachineArn=sm)["executions"]
    assert len(runs) == 1


@pytest.mark.parametrize("body", [
    {"item": "coffee", "qty": 0},
    {"item": "coffee", "qty": 2.5},
    {"item": "coffee", "qty": True},
    {"item": "Coffee!", "qty": 1},
    {"orderId": "short", "item": "coffee", "qty": 1},
    ["not", "an", "object"],
])
def test_bad_input_is_400_and_stores_nothing(aws, body):
    create, get, ddb, sm = aws
    code, _ = post(create, body)
    assert code == 400
    assert ddb.scan(TableName="orders")["Count"] == 0


def test_not_json_is_400(aws):
    create, *_ = aws
    assert post(create, "not json", raw=True)[0] == 400


def test_get_unknown_and_invalid_id(aws):
    _, get, *_ = aws
    assert get.handler({"pathParameters": {"id": "missing-123"}}, None)["statusCode"] == 404
    assert get.handler({"pathParameters": {"id": "../x"}}, None)["statusCode"] == 400


def test_price_and_payment():
    price = importlib.import_module("price_order")
    pay = importlib.import_module("charge_payment")
    out = price.handler({"orderId": "o-1", "item": "coffee", "qty": 2}, None)
    assert out["total"] == 3000 and out["unitPrice"] == 1500
    with pytest.raises(price.InvalidOrder):
        price.handler({"orderId": "o-2", "item": "pizza", "qty": 1}, None)
    assert pay.handler({"orderId": "o-1", "total": 3000}, None) == {"status": "PAID", "paymentId": "pay-o-1"}
    with pytest.raises(pay.PaymentDeclined):
        pay.handler({"orderId": "o-3", "total": 15000}, None)
    assert type(pay.PaymentDeclined()).__name__ == "PaymentDeclined"   # = error name in Step Functions
