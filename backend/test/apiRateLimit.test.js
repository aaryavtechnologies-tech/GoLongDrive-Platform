const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const apiRateLimit = require('../src/middleware/apiRateLimit');
const { generateAccessToken } = require('../src/services/auth.service');

test('drivers behind one IP have independent limits and invalid tokens stay anonymous', async t => {
  process.env.JWT_SECRET = require('node:crypto').randomBytes(32).toString('hex');
  const app = express();
  app.use(apiRateLimit(true));
  app.get('/', (_, res) => res.sendStatus(204));
  const server = app.listen(0, '127.0.0.1');
  t.after(() => server.close());
  await require('node:events').once(server, 'listening');
  const get = token => fetch('http://127.0.0.1:' + server.address().port, {
    headers: token ? { Authorization: 'Bearer ' + token } : {},
  });
  const driver = id => generateAccessToken({ id, role: 'driver' });
  const a = driver('a');
  for (let i = 0; i < 100; i++) assert.equal((await get(a)).status, 204);
  assert.equal((await get(driver('a'))).status, 429);
  assert.equal((await get(driver('b'))).status, 204);
  assert.equal((await get('invalid')).headers.get('ratelimit-remaining'), '99');
  assert.equal((await get()).headers.get('ratelimit-remaining'), '98');
});
