const test = require('node:test');
const assert = require('node:assert/strict');
const { tips, tipForHour, sendHourlyCustomerTip } = require('../src/cron/hourlyCustomerTips');
const { payload } = require('../src/services/push.service');

test('rotates one hundred forty distinct customer messages on consecutive hours', () => {
  assert.equal(tips.length, 140);
  assert.equal(new Set(tips.map(item => item[0])).size, 140);
  const start = Date.UTC(2026, 0, 1);
  for (let hour = 0; hour < 140; hour++) {
    assert.deepEqual(tipForHour(new Date(start + hour * 3600000)), tips[(Math.floor(start / 3600000) + hour) % 140]);
  }
  assert.deepEqual(tipForHour(new Date(start + 140 * 3600000)), tipForHour(new Date(start)));
});

test('claims each hour once and addresses only customer devices', async () => {
  const ids = new Set();
  const sent = [];
  const collection = { async insertOne(doc) {
    if (ids.has(doc._id)) throw Object.assign(new Error('duplicate'), { code: 11000 });
    ids.add(doc._id);
  } };
  const send = async (...args) => { sent.push(args); return true; };
  const now = new Date('2026-12-15T09:00:00Z');
  assert.equal(await sendHourlyCustomerTip(now, collection, send), true);
  assert.equal(await sendHourlyCustomerTip(new Date('2026-12-15T09:30:00Z'), collection, send), false);
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0].slice(0, 4), ['customer', null, 'tip', null]);
  assert.deepEqual(sent[0][4], tipForHour(now));
});

test('hourly tips use a separate Android channel and open-safe payload', () => {
  const message = payload('tip', null, tips[0]);
  assert.equal(message.android.notification.channelId, 'golongdrive_tips');
  assert.equal(message.android.priority, 'normal');
  assert.deepEqual(message.data, { event: 'tip' });
});
