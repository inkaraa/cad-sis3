const http = require('http');
const os = require('os');
const crypto = require('crypto');
const { SNSClient, PublishCommand } = require('@aws-sdk/client-sns');

const PORT = process.env.PORT || 8080;
const GREETING = process.env.GREETING || 'Hello from ECS Fargate';
const TOPIC_ARN = process.env.TOPIC_ARN;            // подставляет шаблон CloudFormation
const ENV = process.env.APP_ENV || 'local';
const FAULT_INJECTION = process.env.FAULT_INJECTION === 'enabled'; // только не в prod: для теста аларма 5xx

// ---------- SIS 4: X-Ray (включается, только если рядом есть X-Ray daemon) ----------
let AWSXRay = null;
if (process.env.AWS_XRAY_DAEMON_ADDRESS) {
  AWSXRay = require('aws-xray-sdk-core');
  AWSXRay.setContextMissingStrategy('LOG_ERROR');   // ошибка трассировки не должна ломать запрос
}
const sns = AWSXRay ? AWSXRay.captureAWSv3Client(new SNSClient({})) : new SNSClient({});

// ---------- SIS 4: structured logging - одна строка = один JSON-объект ----------
// Никогда не пишем в лог тело запроса и заголовки (там могут быть токены).
function log(level, message, fields = {}) {
  const line = { timestamp: new Date().toISOString(), level, message, service: 'orders-api', env: ENV, ...fields };
  (level === 'ERROR' ? console.error : console.log)(JSON.stringify(line));
}

// correlationId: берём из заголовка клиента (если он безопасный) или создаём новый
function correlationIdFrom(req) {
  const h = req.headers['x-correlation-id'];
  return typeof h === 'string' && /^[A-Za-z0-9-]{8,64}$/.test(h) ? h : crypto.randomUUID();
}

function send(res, code, obj, cid) {
  res.writeHead(code, { 'Content-Type': 'application/json', 'X-Correlation-Id': cid });
  res.end(JSON.stringify(obj));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.on('data', (chunk) => {
      data += chunk;
      if (data.length > 10000) req.destroy(); // защита от слишком больших запросов
    });
    req.on('end', () => resolve(data));
    req.on('error', reject);
  });
}

async function handleOrder(req, res, cid, t0) {
  const done = (status, extra) =>
    log(status >= 500 ? 'ERROR' : status >= 400 ? 'WARN' : 'INFO', 'request',
      { method: 'POST', path: '/orders', status, durationMs: Date.now() - t0, correlationId: cid, ...extra });

  let order;
  try {
    order = JSON.parse(await readBody(req));
  } catch {
    done(400, { failureType: 'InvalidJson' });
    return send(res, 400, { error: 'body must be JSON', correlationId: cid }, cid);
  }

  const orderId = order.orderId;
  const total = Number(order.total ?? 0);
  if (typeof orderId !== 'string' || orderId.length === 0 || orderId.length > 100 || Number.isNaN(total)) {
    done(400, { failureType: 'ValidationError' });
    return send(res, 400, { error: 'need {"orderId": "text", "total": number}', correlationId: cid }, cid);
  }
  if (FAULT_INJECTION && order.simulate === 'error') {
    done(500, { orderId, failureType: 'SimulatedFailure' });
    return send(res, 500, { error: 'simulated failure', correlationId: cid }, cid);
  }
  if (!TOPIC_ARN) {
    done(500, { orderId, failureType: 'ConfigError' });
    return send(res, 500, { error: 'TOPIC_ARN is not set', correlationId: cid }, cid);
  }

  try {
    const out = await sns.send(new PublishCommand({
      TopicArn: TOPIC_ARN,
      // acceptedAt нужен consumer-у, чтобы посчитать задержку "заказ принят -> записан в БД"
      Message: JSON.stringify({ orderId, total, correlationId: cid, acceptedAt: Date.now() }),
      MessageAttributes: {
        eventType: { DataType: 'String', StringValue: 'OrderPlaced' },
        correlationId: { DataType: 'String', StringValue: cid },
      },
    }));
    done(202, { orderId, messageId: out.MessageId });
    return send(res, 202, { status: 'accepted', orderId, messageId: out.MessageId, correlationId: cid }, cid);
  } catch (err) {
    done(500, { orderId, failureType: err.name || 'PublishError' });
    return send(res, 500, { error: 'could not publish order', correlationId: cid }, cid);
  }
}

async function route(req, res) {
  const t0 = Date.now();
  const cid = correlationIdFrom(req);
  if (req.method === 'POST' && req.url === '/orders') return handleOrder(req, res, cid, t0);
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'X-Correlation-Id': cid });
  res.end(`<h1>${GREETING}</h1><p>Served by container: <b>${os.hostname()}</b></p>`);
  log('INFO', 'request', { method: req.method, path: req.url, status: 200, durationMs: Date.now() - t0, correlationId: cid });
}

// Обёртка X-Ray: один сегмент на запрос. /health не трассируем (его ALB дёргает каждые 15 с).
async function traced(req, res) {
  let seg = null;
  try {
    const header = AWSXRay.utils.processTraceData(req.headers['x-amzn-trace-id']);
    seg = new AWSXRay.Segment('sis3-orders-api', header.root, header.parent);
    if (AWSXRay.middleware.resolveSampling) AWSXRay.middleware.resolveSampling(header, seg, res);
    seg.addIncomingRequestData(new AWSXRay.middleware.IncomingRequestData(req));
  } catch (e) {
    log('WARN', 'xray_segment_failed', { failureType: e.name });
    return route(req, res);
  }
  const ns = AWSXRay.getNamespace();
  await ns.runPromise(async () => {
    AWSXRay.setSegment(seg);
    try {
      await route(req, res);
    } finally {
      try { seg.http.close(res); seg.close(); } catch { /* трассировка не должна ломать ответ */ }
    }
  });
}

const server = http.createServer(async (req, res) => {
  if (req.url === '/health') {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    return res.end('ok');
  }
  try {
    await (AWSXRay ? traced(req, res) : route(req, res));
  } catch (err) {
    log('ERROR', 'unhandled', { failureType: err.name });
    if (!res.headersSent) send(res, 500, { error: 'internal error' }, 'none');
  }
});

// Сервер стартует только при `node server.js`; тесты импортируют его и слушают свой порт
if (require.main === module) {
  server.listen(PORT, '0.0.0.0', () => log('INFO', 'listening', { port: Number(PORT) }));
}

module.exports = { server };

process.on('SIGTERM', () => {
  log('INFO', 'sigterm', {});
  server.close(() => process.exit(0));
});
