# SIS 2 — serverless orders (Lambda, API Gateway, Step Functions)

```
browser ──HTTPS──► CloudFront ──OAC──► S3 (private): index.html, app.js, config.js
   │
   └── fetch ──► HTTP API ($default, CORS = CloudFront origin only, throttling 10 rps / burst 20)
                   ├─ POST /orders     ──► Lambda create-order:live ──► DynamoDB Orders (PENDING)
                   │                                                 └─► Step Functions StartExecution (name = orderId)
                   └─ GET /orders/{id} ──► Lambda get-order:live    ──► DynamoDB Orders (read)

Step Functions (Standard) order workflow:
  ValidateAndPrice (Lambda) ─► ReserveStock (DynamoDB UpdateItem, stock >= qty) ─► ChargePayment (Lambda) ─► IsPaid? ─► MarkConfirmed
        │ InvalidOrder                │ ConditionalCheckFailed                     │ PaymentDeclined / any error
        ▼                             ▼                                            ▼
   MarkRejected → Fail          MarkOutOfStock → Fail                 ReleaseStock (compensation) → MarkDeclined / MarkFailed → Fail
```

| Requirement (weeks 7–8) | Where |
|---|---|
| S3 + CloudFront static content | `SiteBucket` (private, encrypted), `SiteOac`, `SiteDistribution` (HTTPS only) |
| DynamoDB with sensible keys and backups | `OrdersTable` (pk `orderId`), `StockTable` (pk `sku`), on-demand, point-in-time recovery on both |
| Lambda behind API Gateway | HTTP API, routes `POST /orders`, `GET /orders/{id}`, proxy integration to alias `live` |
| Least-privilege role per function | `CreateOrderRole` (PutItem/GetItem on Orders + StartExecution), `GetOrderRole` (GetItem only), price/charge: logs only |
| Published version and alias | `*Version` + `*Alias` (`live`); API and workflow call the alias, never `$LATEST` |
| Multi-step operation in Step Functions | `OrderWorkflow`: Retry only transient errors with backoff + jitter, Catch business errors by name, compensation, timeouts on every task |

## Run

```bash
./sis2/deploy.sh dev     # ~5 min (CloudFront); prints Site and API URLs
./sis2/test.sh dev       # 16 checks through the real API
./sis2/destroy.sh dev    # empties buckets, deletes both stacks
python3 -m pytest sis2/tests -q   # local tests with moto, no AWS needed
```
