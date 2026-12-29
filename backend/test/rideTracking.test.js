const test = require('node:test');
const assert = require('node:assert/strict');
const Booking = require('../src/models/Booking.model');
const Driver = require('../src/models/Driver.model');
const socket = require('../src/config/socket');
const push = require('../src/services/push.service');
const maps = require('../src/services/maps.service');
const { saveRideLocation, distanceMeters } = require('../src/services/rideTracking.service');

test('active ride location goes only to its authenticated passenger', async t => {
  const ride = { _id: 'ride-a', bookingId: 'CAB-1', customer: 'customer-a',
    driver: 'driver-a', rideStatus: 'Driver Accepted', pickupLat: 24, pickupLng: 73 };
  const emissions = [];
  t.mock.method(Booking, 'findOne', query => {
    assert.equal(query.driver, 'driver-a');
    assert.ok(query.rideStatus.$in.includes('Driver Accepted'));
    return { select() { return this; }, lean: async () => ride };
  });
  t.mock.method(Booking, 'exists', async query => query.driver === 'driver-a');
  t.mock.method(Driver, 'findById', () => ({ select() { return this; },
    lean: async () => ({ currentLocation: { lat: 23, lng: 72,
      updatedAt: new Date(Date.now() - 10000) } }) }));
  t.mock.method(Driver, 'updateOne', async () => ({ modifiedCount: 1 }));
  t.mock.method(socket, 'getIO', () => ({ to(room) {
    return { emit(event, payload) { emissions.push({ room, event, payload }); } };
  } }));
  const fix = await saveRideLocation({ bookingId: 'CAB-1', driverId: 'driver-a',
    latitude: 23.0001, longitude: 72.0001, accuracy: 12,
    timestamp: Date.now(), heading: 92 });
  assert.equal(fix.bookingId, 'CAB-1');
  assert.equal(emissions.length, 1);
  assert.equal(emissions[0].room, 'customer:customer-a');
  assert.equal(emissions[0].event, 'driver:location');
  assert.equal(emissions[0].payload.heading, 92);
  assert.equal('driverId' in emissions[0].payload, false);
});

test('tracking rejects old, inaccurate and unassigned points', async t => {
  let lookups = 0;
  t.mock.method(Booking, 'findOne', () => { lookups++; return { select() { return this; },
    lean: async () => null }; });
  const base = { bookingId: 'CAB-2', driverId: 'driver-b', latitude: 23,
    longitude: 72, heading: 0 };
  assert.equal(await saveRideLocation({ ...base, accuracy: 10,
    timestamp: Date.now() - 65000 }), null);
  assert.equal(await saveRideLocation({ ...base, accuracy: 150,
    timestamp: Date.now() }), null);
  assert.equal(lookups, 0);
  assert.equal(await saveRideLocation({ ...base, accuracy: 10,
    timestamp: Date.now() }), null);
  assert.equal(lookups, 1);
  assert.ok(distanceMeters({ lat: 23, lng: 72 }, { lat: 23.001, lng: 72 }) > 100);
});

test('arriving notification is claimed once near the pickup', async t => {
  const ride = { _id: 'ride-c', bookingId: 'CAB-3', customer: 'customer-c',
    driver: 'driver-c', rideStatus: 'Driver Accepted', pickupLat: 23,
    pickupLng: 72 };
  t.mock.method(Booking, 'findOne', () => ({ select() { return this; },
    lean: async () => ride }));
  t.mock.method(Booking, 'exists', async () => true);
  t.mock.method(Driver, 'findById', () => ({ select() { return this; },
    lean: async () => ({ currentLocation: {} }) }));
  t.mock.method(Driver, 'updateOne', async () => ({ modifiedCount: 1 }));
  let claims = 0;
  t.mock.method(Booking, 'updateOne', async query => {
    assert.equal(query.arrivalNotifiedAt.$exists, false);
    return { modifiedCount: claims++ === 0 ? 1 : 0 };
  });
  t.mock.method(socket, 'getIO', () => ({ to() { return { emit() {} }; } }));
  const notices = [];
  t.mock.method(push, 'pushRide', (...args) => notices.push(args));
  for (let i = 0; i < 2; i++) {
    await saveRideLocation({ bookingId: 'CAB-3', driverId: 'driver-c',
      latitude: 23.0001, longitude: 72, accuracy: 8,
      timestamp: Date.now(), heading: 0 });
  }
  assert.equal(notices.length, 1);
  assert.deepEqual(notices[0].slice(0, 3), ['customer', 'customer-c', 'arriving']);
});

test('live routing never returns a made-up line when Maps is unavailable', async t => {
  const google = process.env.GOOGLE_MAPS_API_KEY;
  const ola = process.env.OLA_MAPS_API_KEY;
  process.env.GOOGLE_MAPS_API_KEY = '';
  process.env.OLA_MAPS_API_KEY = '';
  t.after(() => {
    if (google === undefined) delete process.env.GOOGLE_MAPS_API_KEY;
    else process.env.GOOGLE_MAPS_API_KEY = google;
    if (ola === undefined) delete process.env.OLA_MAPS_API_KEY;
    else process.env.OLA_MAPS_API_KEY = ola;
  });
  await assert.rejects(() => maps.getRoute(23, 72, 23.01, 72.01,
    { strict: true }), /not configured/);
});
