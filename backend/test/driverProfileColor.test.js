const test = require('node:test');
const assert = require('node:assert/strict');
const Driver = require('../src/models/Driver.model');
const { updateProfile } = require('../src/controllers/driver.controller');

test('driver can add vehicle color without replacing other vehicle fields', async t => {
  let update;
  t.mock.method(Driver, 'findByIdAndUpdate', async (id, changes) => {
    assert.equal(id, 'driver-1');
    update = changes.$set;
    return { _id: id, vehicle: { color: update['vehicle.color'] } };
  });
  const result = await new Promise((resolve, reject) => updateProfile({
    user: { _id: 'driver-1' }, body: { vehicle: { color: 'White', model: 'Swift' } },
  }, { status() { return this; }, json(value) { resolve(value); } }, reject));
  assert.equal(update['vehicle.color'], 'White');
  assert.equal(update['vehicle.model'], 'Swift');
  assert.equal('vehicle' in update, false);
  assert.equal(result.data.driver.vehicle.color, 'White');
});
