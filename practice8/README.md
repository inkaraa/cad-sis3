# CAD Practice 8 — Observability, operations and cost

Small orders API used to practise the Week 13 observability tools.
Region: `eu-north-1` (Stockholm). Everything is defined in `template.yaml` (CloudFormation).

```
client ──HTTPS──► API Gateway (REST, stage prod, X-Ray on)
                     │
                     ▼
                  Lambda cad-p8-orders (Python 3.13, Active tracing, JSON logs)
                     │  PutItem                    │ EMF log lines
                     ▼                             ▼
                  DynamoDB cad-p8-orders      CloudWatch Logs ──► metric CourseProject/Orders
                                                                    (OrdersPlaced, OrdersFailed)
  CloudWatch alarm cad-p8-api-5xx-rate ──► SNS cad-p8-alerts ──► e-mail
  Dashboard cad-p8-orders · Budget cad-p8-monthly (5 USD, 50% / 100%)
```

## What maps to which Practice 8 step

| Step | Where |
|---|---|
| 1 Custom metric | EMF in the Lambda code → namespace `CourseProject/Orders`, metrics `OrdersPlaced`, `OrdersFailed`, 2 dimensions (`Stage`, `Route`) |
| 2 Logs Insights query | Saved query `cad-p8 errors by type` (resource `ErrorsByTypeQuery`), text below |
| 3 Alarm + SNS | `cad-p8-api-5xx-rate`: API 5xx **rate** > 5 % in 2 of 3 one-minute periods, missing data = notBreaching → SNS e-mail |
| 4 Dashboard | `cad-p8-orders`: alarm status + traffic, errors, latency (p50/p95/p99), saturation. Exported JSON: `dashboard.json` |
| 5 Tracing | Lambda `Tracing: Active` + API stage `TracingEnabled: true` (REST API) |
| 6 Budget | `cad-p8-monthly`, created by `deploy.sh` (AWS::Budgets::Budget is not available in eu-north-1) |
| 8 Clean up | `destroy.sh`; log group retention 14 days; no custom sampling rule was created |

## Run

```bash
./deploy.sh your@email.com     # then confirm the SNS e-mail
./status.sh                    # subscription + alarm state + custom metrics
./test.sh happy                # 20 valid orders (201)
./test.sh bad                  # invalid input (400, not an alarm)
./test.sh fail                 # simulated failure (500) for ~4 min -> alarm ALARM
./test.sh recover              # healthy traffic -> alarm back to OK
./destroy.sh                   # exports dashboard.json, deletes everything, verifies
```

## Logs Insights queries

Saved query — errors by type:
```
fields @timestamp, failureType, route
| filter level in ["ERROR", "WARN", "WARNING"]
| stats count(*) as n by level, failureType, route
| sort n desc
| limit 20
```

Everything for one request (paste a correlationId from a response header):
```
fields @timestamp, level, message, failureType, orderId
| filter correlationId = "PASTE-ID-HERE"
| sort @timestamp asc
```

## Design notes
- Alarm is on API Gateway 5xx **rate**, not Lambda `Errors`: the function catches exceptions and returns 500, so Lambda `Errors` stays 0.
- `orderId` and `correlationId` are logged, never used as metric dimensions (unbounded values = unbounded cost).
- REST API instead of HTTP API because HTTP APIs have no X-Ray support.
- No full `event` is logged (it would contain headers / tokens).
