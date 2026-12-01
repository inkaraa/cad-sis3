// Unit tests for the orders API. Run: npm test  (uses the built-in node:test runner, no extra packages)
// They need no AWS access: TOPIC_ARN is unset, so a valid order stops before calling SNS.
delete process.env.TOPIC_ARN;

const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { server } = require('./server');

let base;

before(async () => {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve)); // 0 = any free port
  base = `http://127.0.0.1:${server.address().port}`;
});

after(() => new Promise((resolve) => server.close(resolve)));

test('GET /health returns 200 ok (ALB health check path)', async () => {
  const res = await fetch(`${base}/health`);
  assert.equal(res.status, 200);
  assert.equal(await res.text(), 'okk'); // FAILURE CASE: deliberately wrong
});

test('POST /orders with a non-JSON body returns 400', async () => {
  const res = await fetch(`${base}/orders`, { method: 'POST', body: 'not json' });
  assert.equal(res.status, 400);
  assert.deepEqual(await res.json(), { error: 'body must be JSON' });
});

test('POST /orders without orderId returns 400', async () => {
  const res = await fetch(`${base}/orders`, { method: 'POST', body: JSON.stringify({ total: 5 }) });
  assert.equal(res.status, 400);
});

test('POST /orders with a non-numeric total returns 400', async () => {
  const res = await fetch(`${base}/orders`, {
    method: 'POST',
    body: JSON.stringify({ orderId: 'o-1', total: 'abc' }),
  });
  assert.equal(res.status, 400);
});

test('valid order passes validation and only then needs TOPIC_ARN', async () => {
  const res = await fetch(`${base}/orders`, {
    method: 'POST',
    body: JSON.stringify({ orderId: 'o-1', total: 100 }),
  });
  assert.equal(res.status, 500);
  assert.deepEqual(await res.json(), { error: 'TOPIC_ARN is not set' });
});
