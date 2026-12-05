#!/usr/bin/env bash
# SIS 4 traffic generator for the dashboard, the alarms and the traces.
#   ./sis4/test.sh <ALB_URL> happy     # 30 valid orders (202)
#   ./sis4/test.sh <ALB_URL> dup       # the same orderId twice -> consumer logs order_duplicate_skipped
#   ./sis4/test.sh <ALB_URL> bad       # invalid input -> 400 (a client error, not an alarm)
#   ./sis4/test.sh <ALB_URL> poison    # one poison order -> 5 failed attempts -> DLQ -> DLQ alarm (~25 min)
#   ./sis4/test.sh <ALB_URL> fail      # ~4 min of 50% simulated 5xx -> 5xx-rate alarm goes to ALARM
#   ./sis4/test.sh <ALB_URL> recover   # ~4 min of healthy traffic -> alarm back to OK
# Every request sends an X-Correlation-Id, printed so it can be pasted into the saved query
# "sis3-dev one order end-to-end".
set -euo pipefail
URL="${1:?ALB URL, e.g. http://sis3-dev-Alb-xxxx.eu-north-1.elb.amazonaws.com}"
MODE="${2:?happy | dup | bad | poison | fail | recover}"
RUN="t$(date +%s)"

order() { # $1 orderId, $2 extra JSON fields (optional)
  local cid="$RUN-$1"
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$URL/orders" \
    -H "Content-Type: application/json" -H "X-Correlation-Id: $cid" \
    -d "{\"orderId\":\"$1\",\"total\":10${2:+,$2}}")
  echo "$code  orderId=$1  correlationId=$cid"
}

case "$MODE" in
  happy)   for i in $(seq 1 30); do order "$RUN-o$i"; sleep 1; done ;;
  dup)     order "$RUN-dup"; order "$RUN-dup" ;;
  bad)     curl -s -X POST "$URL/orders" -d 'not json'; echo
           curl -s -X POST "$URL/orders" -d '{"total":5}'; echo ;;
  poison)  order "$RUN-poison" ;;
  fail)    end=$(( $(date +%s) + 240 ))
           while [ "$(date +%s)" -lt "$end" ]; do
             order "$RUN-f$RANDOM" '"simulate":"error"'; order "$RUN-ok$RANDOM"; sleep 2
           done ;;
  recover) end=$(( $(date +%s) + 240 ))
           while [ "$(date +%s)" -lt "$end" ]; do order "$RUN-r$RANDOM"; sleep 2; done ;;
  *) echo "unknown mode $MODE"; exit 1 ;;
esac
