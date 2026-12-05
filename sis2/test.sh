#!/usr/bin/env bash
# SIS 2 tests through the real API:  ./sis2/test.sh [env]
# Prints one line per test: PASS/FAIL, what was expected, what came back.
set -uo pipefail
ENV="${1:-dev}"
export AWS_DEFAULT_REGION="${AWS_REGION:-eu-north-1}"
out() {
  aws cloudformation describe-stacks --stack-name "sis2-$ENV-app" \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text
}
API=$(out ApiUrl); SITE=$(out SiteUrl); BUCKET=$(out SiteBucketName)
echo "API $API"; echo "Site $SITE"
RUN="t$(date +%s)"
pass=0; fail=0

check() {  # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS  $1  (got $3)"; pass=$((pass+1)); else echo "FAIL  $1  (expected $2, got $3)"; fail=$((fail+1)); fi
}
post() {   # json -> "code body"
  curl -s -o /tmp/sis2_body -w "%{http_code}" -X POST "$API/orders" -H 'content-type: application/json' -d "$1"
}
j() { printf '{"orderId":"%s","item":"%s","qty":%s}' "$1" "$2" "$3"; }   # no escaped quotes: macOS bash 3.2 mangles \" inside $( )
field() { python3 -c "import json,sys; print(json.load(open('/tmp/sis2_body')).get('$1',''))"; }
wait_status() {  # orderId -> final status
  for _ in $(seq 1 30); do
    sleep 1
    curl -s -o /tmp/sis2_body "$API/orders/$1"
    s=$(field status)
    case "$s" in PENDING|"") ;; *) echo "$s"; return;; esac
  done
  echo "TIMEOUT"
}

echo "== 1 Site is served by CloudFront over HTTPS"
check "GET $SITE/" 200 "$(curl -s -o /dev/null -w '%{http_code}' "$SITE/")"
check "same file straight from S3 is refused (bucket private, OAC)" 403 \
  "$(curl -s -o /dev/null -w '%{http_code}' "https://$BUCKET.s3.$AWS_DEFAULT_REGION.amazonaws.com/index.html")"

echo "== 2 Happy path: 2 coffees -> CONFIRMED"
check "POST valid order" 202 "$(post "$(j "$RUN-ok" coffee 2)")"
check "workflow result" CONFIRMED "$(wait_status "$RUN-ok")"
check "total 2 x 1500" 3000 "$(field total)"

echo "== 3 Idempotency: same orderId again -> no second order"
check "POST same orderId" 200 "$(post "$(j "$RUN-ok" coffee 2)")"
check "duplicate flag" True "$(field duplicate)"

echo "== 4 Bad input is stopped at the API (no workflow)"
check "body is not JSON" 400 "$(post 'not json')"
check "qty 0" 400 "$(post "$(j "$RUN-bad" coffee 0)")"

echo "== 5 Business errors are caught by the workflow"
post "$(j "$RUN-pizza" pizza 1)" >/dev/null
check "unknown item -> Catch InvalidOrder" REJECTED "$(wait_status "$RUN-pizza")"
post "$(j "$RUN-big" coffee 10)" >/dev/null
check "15000 KZT -> PaymentDeclined -> ReleaseStock" DECLINED "$(wait_status "$RUN-big")"
post "$(j "$RUN-croissant" croissant 5)" >/dev/null
check "5 croissants, 3 in stock -> ConditionalCheckFailed" OUT_OF_STOCK "$(wait_status "$RUN-croissant")"

echo "== 6 Not found and wrong route"
check "GET unknown order" 404 "$(curl -s -o /dev/null -w '%{http_code}' "$API/orders/$RUN-nothing")"
check "DELETE /orders (no such route)" 404 "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$API/orders")"

echo "== 7 CORS: only the CloudFront site may call the API from a browser"
allow=$(curl -s -D - -o /dev/null -X OPTIONS "$API/orders" -H "Origin: $SITE" \
  -H 'Access-Control-Request-Method: POST' | tr -d '\r' | awk -F': ' 'tolower($1)=="access-control-allow-origin"{print $2}')
check "preflight from the site" "$SITE" "$allow"
other=$(curl -s -D - -o /dev/null -X OPTIONS "$API/orders" -H "Origin: https://evil.example" \
  -H 'Access-Control-Request-Method: POST' | tr -d '\r' | awk -F': ' 'tolower($1)=="access-control-allow-origin"{print $2}')
check "preflight from another site" "" "$other"

echo
echo "Run id: $RUN   passed: $pass   failed: $fail"
