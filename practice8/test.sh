#!/usr/bin/env bash
# Usage: ./test.sh happy | bad | fail | recover
set -euo pipefail
REGION="${AWS_REGION:-eu-north-1}"
URL=$(aws cloudformation describe-stacks --region "$REGION" --stack-name cad-p8 \
  --query "Stacks[0].Outputs[?OutputKey=='ApiUrl'].OutputValue" --output text)

post() {  # $1 = JSON body
  curl -s -o /dev/null -w "%{http_code}" -X POST "$URL" \
    -H "Content-Type: application/json" -d "$1"
}

case "${1:-}" in
  happy)   # Test 1: normal orders -> 201, OrdersPlaced metric, traces
    echo "Sending 20 valid orders to $URL"
    for i in $(seq 1 20); do printf "%s " "$(post '{"item":"coffee","qty":1}')"; sleep 1; done
    echo; echo "One full response (note X-Correlation-Id):"
    curl -s -i -X POST "$URL" -H "Content-Type: application/json" -d '{"item":"tea","qty":2}'; echo ;;
  bad)     # Test 2: invalid input -> 400, logged as WARN ValidationError, no alarm
    echo "Sending 3 invalid orders (no 'item'):"
    for i in 1 2 3; do printf "%s " "$(post '{"qty":5}')"; done; echo ;;
  fail)    # Test 3 (failure case): simulated downstream failure -> 500 -> alarm goes to ALARM
    echo "Sending failing requests for ~4 minutes. Started: $(date '+%H:%M:%S')"
    for i in $(seq 1 48); do
      printf "%s " "$(post '{"item":"coffee","simulate":"error"}')"; sleep 5
    done
    echo; echo "Finished: $(date '+%H:%M:%S'). Run ./status.sh - alarm should be ALARM, check e-mail." ;;
  recover) # Test 4: traffic healthy again -> alarm returns to OK
    echo "Sending valid orders for ~4 minutes. Started: $(date '+%H:%M:%S')"
    for i in $(seq 1 48); do printf "%s " "$(post '{"item":"coffee","qty":1}')"; sleep 5; done
    echo; echo "Finished: $(date '+%H:%M:%S'). Run ./status.sh - alarm should be OK." ;;
  *) echo "Usage: ./test.sh happy | bad | fail | recover"; exit 1 ;;
esac
