#!/usr/bin/env bash
# Shows SNS subscription status and alarm state.
set -euo pipefail
REGION="${AWS_REGION:-eu-north-1}"
TOPIC=$(aws sns list-topics --region "$REGION" --query "Topics[?ends_with(TopicArn,':cad-p8-alerts')].TopicArn" --output text)
echo "== SNS subscription (must NOT be PendingConfirmation):"
aws sns list-subscriptions-by-topic --region "$REGION" --topic-arn "$TOPIC" \
  --query 'Subscriptions[].[Protocol,Endpoint,SubscriptionArn]' --output table
echo "== Alarm:"
aws cloudwatch describe-alarms --region "$REGION" --alarm-names cad-p8-api-5xx-rate \
  --query 'MetricAlarms[].[AlarmName,StateValue,StateUpdatedTimestamp]' --output table
echo "== Custom metrics in CourseProject/Orders:"
aws cloudwatch list-metrics --region "$REGION" --namespace CourseProject/Orders \
  --query 'Metrics[].[MetricName,Dimensions[0].Value,Dimensions[1].Value]' --output table
