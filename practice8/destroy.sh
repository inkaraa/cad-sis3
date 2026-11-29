#!/usr/bin/env bash
# Deletes everything Practice 8 created and proves it is gone.
set -uo pipefail
REGION="${AWS_REGION:-eu-north-1}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

echo "== Saving dashboard JSON to the repo before deleting..."
aws cloudwatch get-dashboard --region "$REGION" --dashboard-name cad-p8-orders \
  --query DashboardBody --output text 2>/dev/null | python3 -m json.tool > /tmp/dash.json && mv /tmp/dash.json dashboard.json \
  && echo "dashboard.json saved" || echo "(dashboard already gone)"

echo "== Deleting stack cad-p8 (API, Lambda, table, log group, alarm, SNS, dashboard, query)..."
aws cloudformation delete-stack --region "$REGION" --stack-name cad-p8
aws cloudformation wait stack-delete-complete --region "$REGION" --stack-name cad-p8 && echo "stack deleted"

echo "== Deleting budget..."
aws budgets delete-budget --account-id "$ACCOUNT" --budget-name cad-p8-monthly && echo "budget deleted" || true

echo "== Verification (all should be empty / not found):"
aws cloudformation describe-stacks --region "$REGION" --stack-name cad-p8 2>&1 | tail -1
aws lambda list-functions --region "$REGION" --query "Functions[?starts_with(FunctionName,'cad-p8')].FunctionName" --output text
aws dynamodb list-tables --region "$REGION" --query "TableNames[?starts_with(@,'cad-p8')]" --output text
aws cloudwatch describe-alarms --region "$REGION" --alarm-name-prefix cad-p8 --query 'MetricAlarms[].AlarmName' --output text
aws logs describe-log-groups --region "$REGION" --log-group-name-prefix /aws/lambda/cad-p8 --query 'logGroups[].logGroupName' --output text
echo "Teardown finished at: $(date '+%d %b %Y %H:%M') (local time)"
