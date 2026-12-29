const test = require('node:test');
const assert = require('node:assert/strict');
const { tips, tipForSlot, sendCustomerTip } = require('../src/cron/customerTips');
const { payload } = require('../src/services/push.service');

test('rotates all 200 customer messages on consecutive two-hour slots', () => {
  assert.equal(tips.length, 200);
  assert.equal(new Set(tips.map(item => item[0])).size, 200);
  const start = Date.UTC(2026, 0, 1);
  for (let slot = 0; slot < 200; slot++) {
    assert.deepEqual(tipForSlot(new Date(start + slot * 7200000)), tips[(Math.floor(start / 7200000) + slot) % 200]);
  }
  assert.deepEqual(tipForSlot(new Date(start + 200 * 7200000)), tipForSlot(new Date(start)));
});

test('claims each two-hour slot once and addresses only customer devices', async () => {
  const ids = new Set();
  const sent = [];
  const collection = { async insertOne(doc) {
    if (ids.has(doc._id)) throw Object.assign(new Error('duplicate'), { code: 11000 });
    ids.add(doc._id);
  } };
  const send = async (...args) => { sent.push(args); return true; };
  const now = new Date('2026-12-15T08:00:00Z');
  assert.equal(await sendCustomerTip(now, collection, send), true);
  assert.equal(await sendCustomerTip(new Date('2026-12-15T09:30:00Z'), collection, send), false);
  assert.equal(await sendCustomerTip(new Date('2026-12-15T10:00:00Z'), collection, send), true);
  assert.equal(sent.length, 2);
  assert.deepEqual(sent[0].slice(0, 4), ['customer', null, 'tip', null]);
  assert.deepEqual(sent[0][4], tipForSlot(now));
  assert.deepEqual(sent[1][4], tipForSlot(new Date('2026-12-15T10:00:00Z')));
});

test('a failed send releases its slot so the next check can retry', async () => {
  const ids = new Set();
  const collection = {
    async insertOne(doc) {
      if (ids.has(doc._id)) throw Object.assign(new Error('duplicate'), { code: 11000 });
      ids.add(doc._id);
    },
    async deleteOne(query) { ids.delete(query._id); },
  };
  let calls = 0;
  const send = async () => ++calls > 1;
  const now = new Date('2026-12-15T08:00:00Z');
  assert.equal(await sendCustomerTip(now, collection, send), false);
  assert.equal(await sendCustomerTip(new Date('2026-12-15T08:05:00Z'), collection, send), true);
  assert.equal(await sendCustomerTip(new Date('2026-12-15T08:10:00Z'), collection, send), false);
  assert.equal(calls, 2);
});

test('two-hour tips use a separate Android channel and open-safe payload', () => {
  const message = payload('tip', null, tips[0]);
  assert.equal(message.android.notification.channelId, 'golongdrive_tips');
  assert.equal(message.android.priority, 'normal');
  assert.equal(message.android.ttl, 7200000);
  assert.deepEqual(message.data, { event: 'tip' });
});
