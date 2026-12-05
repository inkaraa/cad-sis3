// Unit tests for the orders API. Run: npm test  (built-in node:test runner, no extra packages)
// They need no AWS access: TOPIC_ARN is unset, so a valid order stops before calling SNS,
// and X-Ray is off because AWS_XRAY_DAEMON_ADDRESS is unset.
delete process.env.TOPIC_ARN;
delete process.env.AWS_XRAY_DAEMON_ADDRESS;
process.env.FAULT_INJECTION = 'enabled';

const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { server } = require('./server');

let base;
const post = (body, headers = {}) =>
  fetch(`${base}/orders`, { method: 'POST', body: typeof body === 'string' ? body : JSON.stringify(body), headers });

before(async () => {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve)); // 0 = any free port
  base = `http://127.0.0.1:${server.address().port}`;
});

after(() => new Promise((resolve) => server.close(resolve)));

test('GET /health returns 200 ok (ALB health check path)', async () => {
  const res = await fetch(`${base}/health`);
  assert.equal(res.status, 200);
  assert.equal(await res.text(), 'ok');
});

test('POST /orders with a non-JSON body returns 400', async () => {
  const res = await post('not json');
  assert.equal(res.status, 400);
  assert.equal((await res.json()).error, 'body must be JSON');
});

test('POST /orders without orderId returns 400', async () => {
  assert.equal((await post({ total: 5 })).status, 400);
});

test('POST /orders with a non-numeric total returns 400', async () => {
  assert.equal((await post({ orderId: 'o-1', total: 'abc' })).status, 400);
});

test('valid order passes validation and only then needs TOPIC_ARN', async () => {
  const res = await post({ orderId: 'o-1', total: 100 });
  assert.equal(res.status, 500);
  assert.equal((await res.json()).error, 'TOPIC_ARN is not set');
});

test('SIS 4: a safe X-Correlation-Id from the client is echoed back', async () => {
  const res = await post('not json', { 'X-Correlation-Id': 'test-corr-12345' });
  assert.equal(res.headers.get('x-correlation-id'), 'test-corr-12345');
  assert.equal((await res.json()).correlationId, 'test-corr-12345');
});

test('SIS 4: an unsafe correlation id is replaced by a generated UUID', async () => {
  const res = await post('not json', { 'X-Correlation-Id': 'bad id; <script>' });
  assert.match(res.headers.get('x-correlation-id'), /^[0-9a-f-]{36}$/);
});

test('SIS 4: fault injection returns 500 (used to trigger the 5xx alarm in dev)', async () => {
  const res = await post({ orderId: 'o-2', simulate: 'error' });
  assert.equal(res.status, 500);
  assert.equal((await res.json()).error, 'simulated failure');
});
