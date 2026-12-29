const test = require('node:test');
const assert = require('node:assert/strict');
const Device = require('../src/models/PushDevice.model');
const { register, unregister } = require('../src/controllers/push.controller');
const { payload, deliver, dispatch } = require('../src/services/push.service');

test('private alerts use only matching accounts and an empty recipient list never broadcasts', async t => {
  const sent = [];
  const devices = [
    { role: 'driver', userId: 'a', token: 'driver-a' },
    { role: 'driver', userId: 'b', token: 'driver-b' },
    { role: 'customer', userId: 'a', token: 'passenger-a' },
  ];
  t.mock.method(Device, 'find', filter => ({
    select() { return this; },
    lean() { return this; },
    cursor() { return this; },
    async eachAsync(send, opts) {
      assert.equal(opts.batchSize, 500);
      const batch = devices.filter(d => d.role === filter.role && filter.userId.$in.includes(d.userId));
      await send(batch);
    },
  }));
  const provider = () => ({ async sendEachForMulticast(m) {
    sent.push(m.tokens);
    return { responses: m.tokens.map(() => ({ success: true })) };
  } });
  await dispatch('driver', [{ _id: 'a' }], 'offer', 'CAB-1', null, provider);
  await dispatch('customer', 'a', 'accepted', 'CAB-1', null, provider);
  await dispatch('driver', ['b'], 'taken', 'CAB-1', null, provider);
  await dispatch('driver', 'b', 'broadcast', null,
    ['Account update', 'Open GoLongDrive to view your notification.'], provider);
  await dispatch('driver', [], 'offer', 'CAB-1', null, provider);
  await dispatch('customer', null, 'cancelled', 'CAB-1', null, provider);
  assert.deepEqual(sent, [['driver-a'], ['passenger-a'], ['driver-b'], ['driver-b']]);
});

const invoke = (handler, body, owner = 'a') => new Promise((resolve, reject) =>
  handler({ user: { _id: owner, role: 'driver' }, body }, { sendStatus: resolve }, reject));
const token = 'abc123:test_token-123456789';

test('device ownership follows authenticated login and stale logout cannot detach it', async t => {
  const devices = new Map();
  t.mock.method(Device, 'updateOne', async (query, update, options) => {
    assert.equal(options.upsert, true);
    devices.set(query.token, update.$set);
  });
  t.mock.method(Device, 'deleteOne', async query => {
    const device = devices.get(query.token);
    if (device?.userId === query.userId && device.role === query.role) devices.delete(query.token);
  });
  const data = { token, userId: 'ignored', role: 'customer', platform: 'android' };
  assert.equal(await invoke(register, data), 204);
  assert.equal(devices.get(token).role, 'driver');
  await invoke(register, data, 'b');
  await invoke(unregister, { token });
  assert.equal(devices.get(token).userId, 'b');
  await invoke(register, { ...data, token: token+'2', previousToken: token }, 'b');
  assert.equal(devices.has(token), false);
  await invoke(unregister, { token: token+'2' }, 'b');
  assert.equal(devices.size, 0);
  await assert.rejects(invoke(register, {token: 'bad', platform:'web'}));
});

test('Android driver offer is data-only and iOS keeps an actionable alert', () => {
  const m = payload('offer', 'CAB-123', null, 'driver');
  assert.equal(m.android.ttl, 600000);
  assert.equal(m.android.priority, 'high');
  assert.equal(m.android.notification, undefined);
  assert.equal(m.notification, undefined);
  assert.equal(m.apns.headers['apns-push-type'], 'alert');
  assert.equal(m.apns.payload.aps.category, 'RIDE_OFFER');
  assert.ok(m.apns.payload.aps.alert.body);
  assert.deepEqual(m.data, {event:'offer',bookingId:'CAB-123'});
  for (const event of ['taken', 'cancelled']) {
    assert.equal(payload(event, 'CAB-123', null, 'driver').notification, undefined);
  }
  for (const event of ['taken','assigned','arrived','accepted','started','completed','cancelled','paid','payment','approved','unavailable','account']) {
    assert.ok(payload(event).notification.title);
  }
});

test('multicast prunes only expired tokens for the same owner', async t => {
  const devices = [1,2,3].map(i=>({_id:i,userId:'driver'+i,token:token+i}));
  const remove = t.mock.method(Device,'deleteMany',async()=>{});
  const client = { sendEachForMulticast: async m => {
    assert.deepEqual(m.tokens,devices.map(d=>d.token));
    return {responses:[{success:true},{success:false,error:{code:'messaging/registration-token-not-registered'}},{success:false,error:{code:'messaging/unavailable'}}]};
  }};
  await deliver(client,devices,payload('arrived','CAB-1'));
  assert.deepEqual(remove.mock.calls[0].arguments[0],{$or:[devices[1]]});
});

test('a customer tip reports failure when every registered device fails', async t => {
  t.mock.method(Device, 'find', filter => ({
    select() { return this; },
    lean() { return this; },
    cursor() { return this; },
    async eachAsync(send) {
      assert.equal(filter.role, 'customer');
      await send([{ _id: 1, userId: 'customer-1', token }]);
    },
  }));
  const provider = () => ({
    async sendEachForMulticast() {
      return { responses: [{ success: false, error: { code: 'messaging/authentication-error' } }] };
    },
  });
  assert.equal(await dispatch('customer', null, 'tip', null, ['Tip', 'Body'], provider), false);
});

test('a customer tip with no registered devices does not consume its slot', async t => {
  t.mock.method(Device, 'find', () => ({
    select() { return this; },
    lean() { return this; },
    cursor() { return this; },
    async eachAsync() {},
  }));
  const provider = () => ({ sendEachForMulticast() {
    throw new Error('No batch should be sent');
  } });
  assert.equal(await dispatch('customer', null, 'tip', null, ['Tip', 'Body'], provider), false);
});
