#!/usr/bin/env bash
# Usage: ./deploy.sh your@email.com
set -euo pipefail
EMAIL="${1:?Usage: ./deploy.sh your@email.com}"
REGION="${AWS_REGION:-eu-north-1}"
STACK=cad-p8

echo "== 1/3 Deploying stack $STACK in $REGION (2-3 min)..."
aws cloudformation deploy \
  --region "$REGION" \
  --stack-name "$STACK" \
  --template-file template.yaml \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides AlertEmail="$EMAIL" \
  --tags Project=cad-practice8

echo "== 2/3 Creating monthly cost budget (5 USD, alerts at 50% and 100%)..."
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
cat > /tmp/cad-p8-budget.json <<EOF
{"BudgetName":"cad-p8-monthly","BudgetType":"COST","TimeUnit":"MONTHLY",
 "BudgetLimit":{"Amount":"5","Unit":"USD"}}
EOF
cat > /tmp/cad-p8-notif.json <<EOF
[{"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":50,"ThresholdType":"PERCENTAGE"},
  "Subscribers":[{"SubscriptionType":"EMAIL","Address":"$EMAIL"}]},
 {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":100,"ThresholdType":"PERCENTAGE"},
  "Subscribers":[{"SubscriptionType":"EMAIL","Address":"$EMAIL"}]}]
EOF
aws budgets create-budget --account-id "$ACCOUNT" \
  --budget file:///tmp/cad-p8-budget.json \
  --notifications-with-subscribers file:///tmp/cad-p8-notif.json \
  && echo "budget created" || echo "budget already exists or billing access blocked (see README)"

echo "== 3/3 Outputs"
aws cloudformation describe-stacks --region "$REGION" --stack-name "$STACK" \
  --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output table

echo
echo ">>> NOW: open your e-mail and click 'Confirm subscription' in the AWS Notifications letter."
echo ">>> Then check: ./status.sh"
