const test = require('node:test');
const assert = require('node:assert/strict');
const Driver = require('../src/models/Driver.model');
const maps = require('../src/services/maps.service');
const { nearbyDrivers, resolveTemporaryId, MAX_AGE_MS } = require('../src/services/nearbyDrivers.service');
const { getNearbyDrivers } = require('../src/controllers/cityRide.controller');

const location = (lat, lng, ageMs = 0) => ({ lat, lng, heading: 72,
  updatedAt: new Date(Date.now() - ageMs) });

test('nearby cars use real fresh locations, vehicle filtering and temporary IDs', async t => {
  const oldSecret = process.env.JWT_SECRET;
  process.env.JWT_SECRET = 'test-secret';
  t.after(() => { process.env.JWT_SECRET = oldSecret; });
  const drivers = [
    { _id: 'driver-a', vehicle: { type: 'Sedan' }, currentLocation: location(23.04, 72.55) },
    { _id: 'driver-b', vehicle: { type: 'Auto' }, currentLocation: location(23.041, 72.551) },
    { _id: 'driver-c', vehicle: { type: 'Sedan' }, currentLocation: location(23.05, 72.56, MAX_AGE_MS + 1) },
    { _id: 'driver-d', vehicle: { type: 'Sedan' }, currentLocation: {} },
  ];
  t.mock.method(Driver, 'find', query => {
    assert.equal(query.onlineStatus, 'online');
    assert.equal(query.availabilityStatus, 'available');
    return { select() { return this; }, lean: async () =>
      drivers.filter(d => d.currentLocation.updatedAt >= query['currentLocation.updatedAt'].$gte) };
  });
  const result = await nearbyDrivers({ lat: 23.04, lng: 72.55,
    vehicleType: 'Car', customerId: 'customer-a' });
  assert.equal(result.length, 1);
  assert.equal(result[0].vehicleType, 'Sedan');
  assert.notEqual(result[0].id, 'driver-a');
  assert.equal(await resolveTemporaryId({ id: result[0].id,
    customerId: 'customer-a', lat: 23.04, lng: 72.55, vehicleType: 'Sedan' }), 'driver-a');
  assert.equal(await resolveTemporaryId({ id: result[0].id,
    customerId: 'customer-b', lat: 23.04, lng: 72.55, vehicleType: 'Sedan' }), null);
  const response = await new Promise((resolve, reject) => getNearbyDrivers({
    user: { _id: 'customer-a' }, query: { lat: '23.04', lng: '72.55', vehicleType: 'Car' },
  }, { status() { return this; }, json(body) { resolve(body.data); } }, reject));
  assert.deepEqual(Object.keys(response.drivers[0]).sort(),
    ['heading', 'id', 'lat', 'lng', 'vehicleType'].sort());
});

test('autocomplete sends pickup bias and session to Places New and exposes provider failure', async t => {
  const oldKey = process.env.GOOGLE_MAPS_API_KEY;
  const oldMode = process.env.GOOGLE_PLACES_API_VERSION;
  process.env.GOOGLE_MAPS_API_KEY = 'test-key';
  process.env.GOOGLE_PLACES_API_VERSION = 'new';
  t.after(() => {
    process.env.GOOGLE_MAPS_API_KEY = oldKey;
    process.env.GOOGLE_PLACES_API_VERSION = oldMode;
  });
  let sent;
  t.mock.method(global, 'fetch', async (url, options) => {
    sent = { url, options, body: JSON.parse(options.body) };
    return { ok: true, json: async () => ({ suggestions: [{ placePrediction: {
      placeId: 'place-1', structuredFormat: { mainText: { text: 'Hospital' },
        secondaryText: { text: 'Ahmedabad' } }, distanceMeters: 850,
    } }] }) };
  });
  const suggestions = await maps.autocomplete('hospital', {
    lat: 23.04, lng: 72.55, sessionToken: 'test-session',
  });
  assert.equal(sent.url, 'https://places.googleapis.com/v1/places:autocomplete');
  assert.equal(sent.body.locationBias.circle.center.latitude, 23.04);
  assert.equal(sent.body.locationBias.circle.center.longitude, 72.55);
  assert.equal(sent.body.origin.longitude, 72.55);
  assert.equal(sent.body.sessionToken, 'test-session');
  assert.equal(suggestions[0].distanceMeters, 850);
  global.fetch.mock.mockImplementation(async () => ({ ok: false, status: 403,
    json: async () => ({ error: { status: 'PERMISSION_DENIED', message: 'API disabled' } }) }));
  await assert.rejects(maps.autocomplete('hospital'), /PERMISSION_DENIED.*API disabled/);
});

test('existing Places key keeps biased legacy search until New is enabled', async t => {
  const oldKey = process.env.GOOGLE_MAPS_API_KEY;
  const oldMode = process.env.GOOGLE_PLACES_API_VERSION;
  process.env.GOOGLE_MAPS_API_KEY = 'test-key';
  delete process.env.GOOGLE_PLACES_API_VERSION;
  t.after(() => {
    process.env.GOOGLE_MAPS_API_KEY = oldKey;
    process.env.GOOGLE_PLACES_API_VERSION = oldMode;
  });
  let url;
  t.mock.method(global, 'fetch', async input => {
    url = new URL(input);
    return { json: async () => ({ status: 'OK', predictions: [{
      place_id: 'place-1', structured_formatting: {
        main_text: 'Hospital', secondary_text: 'Ahmedabad',
      }, distance_meters: 300,
    }] }) };
  });
  const results = await maps.autocomplete('hospital', {
    lat: 23.04, lng: 72.55, sessionToken: 'abc',
  });
  assert.equal(url.pathname, '/maps/api/place/autocomplete/json');
  assert.equal(url.searchParams.get('location'), '23.04,72.55');
  assert.equal(url.searchParams.get('origin'), '23.04,72.55');
  assert.equal(url.searchParams.get('radius'), '20000');
  assert.equal(url.searchParams.get('sessiontoken'), 'abc');
  assert.equal(results[0].distanceMeters, 300);
});
