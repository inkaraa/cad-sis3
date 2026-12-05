#!/usr/bin/env bash
# SIS 2 - one command:  ./sis2/deploy.sh [env]      (default env: dev)
set -euo pipefail

ENV="${1:-dev}"
export AWS_REGION="${AWS_REGION:-eu-north-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
ART_STACK="sis2-${ENV}-artifacts"
APP_STACK="sis2-${ENV}-app"
TAGS="Project=cad-sis3 Component=sis2 Environment=$ENV Owner=aman-inkara"
cd "$(dirname "$0")"

out() {
  aws cloudformation describe-stacks --stack-name "$1" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text
}

echo "==> 0/6 Who am I"
aws sts get-caller-identity --query Account --output text

echo "==> 1/6 Lint"
if command -v cfn-lint >/dev/null 2>&1; then cfn-lint -i W3002 -- template.yaml artifacts.yaml; else echo "    cfn-lint not installed, skipping"; fi

echo "==> 2/6 Artifacts bucket ($ART_STACK)"
aws cloudformation deploy --stack-name "$ART_STACK" --template-file artifacts.yaml \
  --tags $TAGS --no-fail-on-empty-changeset
BUCKET=$(out "$ART_STACK" BucketName)

echo "==> 3/6 Package Lambda code and deploy $APP_STACK (CloudFront takes 3-5 minutes)"
mkdir -p build
aws cloudformation package --template-file template.yaml --s3-bucket "$BUCKET" \
  --output-template-file "build/template.$ENV.yaml" >/dev/null
aws cloudformation deploy --stack-name "$APP_STACK" --template-file "build/template.$ENV.yaml" \
  --parameter-overrides Env="$ENV" --capabilities CAPABILITY_IAM --tags $TAGS --no-fail-on-empty-changeset

API=$(out "$APP_STACK" ApiUrl)
SITE=$(out "$APP_STACK" SiteUrl)
SITE_BUCKET=$(out "$APP_STACK" SiteBucketName)
DIST=$(out "$APP_STACK" DistributionId)
STOCK=$(out "$APP_STACK" StockTableName)

echo "==> 4/6 Stock: coffee 50, tea 50, croissant 3"
for s in coffee:50 tea:50 croissant:3; do
  aws dynamodb put-item --table-name "$STOCK" \
    --item "{\"sku\":{\"S\":\"${s%%:*}\"},\"stock\":{\"N\":\"${s##*:}\"}}"
done

echo "==> 5/6 Upload the site (config.js points the page at the API)"
printf 'window.SIS2_CONFIG = { apiUrl: "%s" };\n' "$API" > build/config.js
aws s3 sync frontend/ "s3://$SITE_BUCKET/" --delete --exclude config.js --quiet
aws s3 cp build/config.js "s3://$SITE_BUCKET/config.js" --cache-control "no-cache" --quiet
aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/*" --query Invalidation.Id --output text

echo "==> 6/6 Smoke test"
curl -s -o /dev/null -w "    site  %{http_code}\n" "$SITE/"
curl -s -w "\n" -X POST "$API/orders" -H 'content-type: application/json' \
  -d "{\"orderId\":\"smoke-$(date +%s)\",\"item\":\"tea\",\"qty\":1}"

echo
echo "Site: $SITE"
echo "API:  $API"
echo "Tests: ./sis2/test.sh $ENV"
