#!/usr/bin/env bash
# SIS 2 teardown:  ./sis2/destroy.sh [env]
set -euo pipefail
ENV="${1:-dev}"
export AWS_REGION="${AWS_REGION:-eu-north-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
ART_STACK="sis2-${ENV}-artifacts"
APP_STACK="sis2-${ENV}-app"

out() {
  aws cloudformation describe-stacks --stack-name "$1" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text 2>/dev/null || true
}

SITE_BUCKET=$(out "$APP_STACK" SiteBucketName)
if [ -n "$SITE_BUCKET" ] && [ "$SITE_BUCKET" != "None" ]; then
  echo "==> Emptying site bucket $SITE_BUCKET"
  aws s3 rm "s3://$SITE_BUCKET" --recursive --quiet
fi
echo "==> Deleting $APP_STACK (CloudFront distribution takes 5-15 minutes to delete)"
aws cloudformation delete-stack --stack-name "$APP_STACK"
aws cloudformation wait stack-delete-complete --stack-name "$APP_STACK"

BUCKET=$(out "$ART_STACK" BucketName)
if [ -n "$BUCKET" ] && [ "$BUCKET" != "None" ]; then
  echo "==> Emptying artifacts bucket $BUCKET"
  aws s3 rm "s3://$BUCKET" --recursive --quiet
fi
echo "==> Deleting $ART_STACK"
aws cloudformation delete-stack --stack-name "$ART_STACK"
aws cloudformation wait stack-delete-complete --stack-name "$ART_STACK"

echo "==> Left over (should be empty):"
aws cloudformation list-stacks --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE \
  --query "StackSummaries[?starts_with(StackName,'sis2-')].StackName" --output text
echo "Done: SIS 2 ($ENV) removed."
