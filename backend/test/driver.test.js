const test = require('node:test');
const assert = require('node:assert/strict');
const Booking = require('../src/models/Booking.model');
const Driver = require('../src/models/Driver.model');
const Earning = require('../src/models/DriverEarning.model');
const Payout = require('../src/models/Payout.model');
const timeline = require('../src/models/BookingTimeline.model');
const { acceptRide, getRideHistory, getCurrentRide, getAvailableRides, getRideDetails } = require('../src/controllers/driver.booking.controller');
const { getDriverEarningsDashboard } = require('../src/controllers/earnings.controller');
const { RIDE_STATUS: status, DRIVER_STATUS, ONLINE_STATUS, AVAILABILITY_STATUS } = require('../src/utils/constants');

const eligibleDriver = () => ({
  driverStatus: DRIVER_STATUS.APPROVED,
  onlineStatus: ONLINE_STATUS.ONLINE,
  availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
  vehicle: { type: 'Sedan' },
});

const invoke = (handler, driverId = 'driver') => new Promise((resolve, reject) => {
  handler({ user: { _id: driverId }, params: { id: 'CAB-1' } }, {
    status(code) { assert.equal(code, 200); return this; },
    json(payload) { resolve(payload.data); },
  }, reject);
});

test('broadcast and assigned rides are claimed conditionally and retries succeed', async t => {
  const ride = { _id: 'id', bookingId: 'CAB-1', vehicleType: 'Sedan', offerExpiresAt: new Date(Date.now() + 10000) };
  t.mock.method(Booking, 'findOne', async query => {
    assert.deepEqual(query, { bookingId: 'CAB-1' });
    return ride;
  });
  t.mock.method(Booking, 'exists', async () => null);
  t.mock.method(Driver, 'findById', () => ({ select: async () => eligibleDriver() }));
  t.mock.method(Booking, 'findById', () => ({
    select() { return this; }, lean: async () => ({ offeredDrivers: [] }),
  }));
  t.mock.method(Driver, 'findByIdAndUpdate', async () => {});
  t.mock.method(timeline, 'create', async () => {});
  const claim = t.mock.method(Booking, 'findOneAndUpdate', async (query, update) => {
    assert.equal(query.rideStatus, ride.rideStatus);
    if (ride.rideStatus === status.DRIVER_ASSIGNED) assert.equal(query.driver, 'driver');
    else assert.deepEqual(query.targetDriver.$in, [null, 'driver']);
    return Object.assign(ride, update.$set);
  });
  for (const state of [status.SEARCHING_DRIVER, status.DRIVER_ASSIGNED]) {
    ride.rideStatus = state;
    ride.driver = state === status.DRIVER_ASSIGNED ? 'driver' : null;
    assert.equal((await invoke(acceptRide)).booking.rideStatus, status.DRIVER_ACCEPTED);
    assert.equal((await invoke(acceptRide)).booking.driver, 'driver');
  }
  assert.equal(claim.mock.callCount(), 2);
});

test('rejects a lost race and an unfinished ride', async t => {
  t.mock.method(Booking, 'findOne', async query => query.driver ? null : { _id: 'id', vehicleType: 'Sedan', rideStatus: status.SEARCHING_DRIVER, offerExpiresAt: new Date(Date.now() + 10000) });
  t.mock.method(Driver, 'findById', () => ({ select: async () => eligibleDriver() }));
  let busy = true;
  t.mock.method(Booking, 'exists', async query => {
    assert.ok(query.rideStatus.$in.includes(status.AWAITING_PAYMENT));
    assert.ok(query.rideStatus.$in.includes(status.DRIVER_ARRIVED));
    return busy;
  });
  const claim = t.mock.method(Booking, 'findOneAndUpdate', async () => null);
  await assert.rejects(invoke(acceptRide), /active ride/);
  assert.equal(claim.mock.callCount(), 0);
  busy = false;
  await assert.rejects(invoke(acceptRide), /no longer available/);
});

test('an expired broadcast cannot be accepted', async t => {
  t.mock.method(Booking, 'findOne', async () => ({
    _id: 'id',
    rideStatus: status.SEARCHING_DRIVER,
    offerExpiresAt: new Date(Date.now() - 1000),
  }));
  const claim = t.mock.method(Booking, 'findOneAndUpdate', async () => {
    throw new Error('expired offer reached claim');
  });
  await assert.rejects(invoke(acceptRide), /expired/);
  assert.equal(claim.mock.callCount(), 0);
});

test('two eligible drivers racing for one offer produce exactly one winner', async t => {
  const state = { driver: null, rideStatus: status.SEARCHING_DRIVER };
  const expiry = new Date(Date.now() + 600000);
  t.mock.method(Booking, 'findOne', async query => {
    if (query.bookingId) return { _id: 'id', bookingId: 'CAB-1',
      vehicleType: 'Sedan', offerExpiresAt: expiry, ...state };
    if (query.driver && state.driver === query.driver &&
        state.rideStatus === status.DRIVER_ACCEPTED) {
      return { _id: 'id', bookingId: 'CAB-1', ...state };
    }
    return null;
  });
  t.mock.method(Booking, 'exists', async () => null);
  t.mock.method(Driver, 'findById', () => ({ select: async () => eligibleDriver() }));
  t.mock.method(Booking, 'findById', () => ({
    select() { return this; }, lean: async () => ({ offeredDrivers: [] }),
  }));
  t.mock.method(Driver, 'findByIdAndUpdate', async () => {});
  t.mock.method(timeline, 'create', async () => {});
  const claims = t.mock.method(Booking, 'findOneAndUpdate', async (query, update) => {
    await new Promise(resolve => setImmediate(resolve));
    if (state.rideStatus !== query.rideStatus || state.driver !== null ||
        query.offerExpiresAt.$gt >= expiry) return null;
    Object.assign(state, update.$set);
    return { _id: 'id', bookingId: 'CAB-1', ...state };
  });
  const results = await Promise.allSettled([
    invoke(acceptRide, 'driver-a'), invoke(acceptRide, 'driver-b'),
  ]);
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 1);
  assert.equal(results.filter(result => result.status === 'rejected').length, 1);
  assert.equal(claims.mock.callCount(), 2);
  assert.ok(['driver-a', 'driver-b'].includes(state.driver));
});

test('closing a 10-second popup leaves its 10-minute offer acceptable', async t => {
  const createdAt = new Date(Date.now() - 11000);
  const ride = { _id: 'id', bookingId: 'CAB-1', vehicleType: 'Sedan',
    rideStatus: status.SEARCHING_DRIVER, driver: null, createdAt,
    offerExpiresAt: new Date(createdAt.getTime() + 600000) };
  t.mock.method(Booking, 'findOne', async () => ride);
  t.mock.method(Booking, 'exists', async () => null);
  t.mock.method(Driver, 'findById', () => ({ select: async () => eligibleDriver() }));
  t.mock.method(Booking, 'findById', () => ({
    select() { return this; }, lean: async () => ({ offeredDrivers: [] }),
  }));
  t.mock.method(Driver, 'findByIdAndUpdate', async () => {});
  t.mock.method(timeline, 'create', async () => {});
  t.mock.method(Booking, 'findOneAndUpdate', async (_, update) =>
    Object.assign(ride, update.$set));
  assert.equal((await invoke(acceptRide)).booking.rideStatus, status.DRIVER_ACCEPTED);
});

test('dashboard handles an empty ledger and uses recorded net earnings and kilometres', async t => {
  const today = new Date(Date.now() + 330 * 60000).toISOString().slice(0, 10);
  const earnings = [], rides = [];
  t.mock.method(Driver, 'findById', () => ({ select: async () => ({ walletBalance: 21 }) }));
  t.mock.method(Earning, 'aggregate', async () => earnings);
  t.mock.method(Booking, 'aggregate', async () => rides);
  t.mock.method(Payout, 'aggregate', async () => []);
  t.mock.method(Earning, 'find', () => ({
    sort() { return this; }, limit() { return this; }, populate() { return this; }, lean() { return []; },
  }));
  const empty = await invoke(getDriverEarningsDashboard);
  assert.equal(empty.today.earnings, 0);
  assert.equal(empty.distanceGraph.length, 7);
  earnings.push({ _id: today, net: 73, commission: 27, gross: 100, week: 73, month: 73 });
  rides.push({ _id: today, km: 1234, count: 1 }, { _id: null, km: 50, count: 2 });
  const data = await invoke(getDriverEarningsDashboard);
  assert.equal(data.today.earnings, 73);
  assert.equal(data.distanceGraph[6].earnings, 73);
  assert.equal(data.lifetime.distanceKm, 1284);
  assert.equal(data.today.ridesCount, 1);
  assert.equal(data.wallet.balance, 21);
});

test('My Rides includes blocking rides for this driver and excludes the ride PIN', async t => {
  t.mock.method(Booking, 'find', query => {
    assert.equal(query.driver, 'driver');
    for (const state of [status.DRIVER_ACCEPTED, status.DRIVER_ARRIVED, status.TRIP_STARTED,
      status.AWAITING_PAYMENT, status.TRIP_COMPLETED]) {
      assert.ok(query.rideStatus.$in.includes(state));
    }
    return {
      select(fields) { assert.equal(fields, '-rideOtp'); return this; },
      sort: async () => [{ rideStatus: status.AWAITING_PAYMENT }],
    };
  });
  assert.equal((await invoke(getRideHistory)).rides[0].rideStatus, status.AWAITING_PAYMENT);
});

test('a busy driver is not offered a ride they cannot accept', async t => {
  t.mock.method(Booking, 'exists', async query => {
    assert.equal(query.driver, 'driver');
    assert.ok(query.rideStatus.$in.includes(status.AWAITING_PAYMENT));
    return { _id: 'unfinished' };
  });
  const data = await invoke(getAvailableRides);
  assert.deepEqual(data, { rides: [], blockedByActiveRide: true });
});

test('offline drivers receive no available ride offers', async t => {
  t.mock.method(Booking, 'exists', async () => null);
  t.mock.method(Driver, 'findById', () => ({
    select: async () => ({ ...eligibleDriver(), onlineStatus: ONLINE_STATUS.OFFLINE }),
  }));
  const query = t.mock.method(Booking, 'find', () => {
    throw new Error('offline driver should not query offers');
  });
  assert.deepEqual((await invoke(getAvailableRides)).rides, []);
  assert.equal(query.mock.callCount(), 0);
});

test('the requested unfinished trip is scoped to the signed-in driver', async t => {
  t.mock.method(Booking, 'findOne', query => {
    assert.equal(query.bookingId, 'CAB-2');
    assert.equal(query.driver, 'driver');
    assert.ok(query.rideStatus.$in.includes(status.DRIVER_ACCEPTED));
    return { populate: async () => ({ bookingId: 'CAB-2' }) };
  });
  const result = await invoke((req, res, next) => {
    getCurrentRide({ ...req, query: { bookingId: 'CAB-2' } }, res, next);
  });
  assert.equal(result.ride.bookingId, 'CAB-2');
});

test('one driver waiting for payment does not block a second driver', async t => {
  t.mock.method(Booking, 'exists', async query => query.driver === 'busy' ? { _id: 'open' } : null);
  t.mock.method(Driver, 'findById', () => ({ select: async () => eligibleDriver() }));
  t.mock.method(Booking, 'find', query => {
    assert.equal(query.driver, null);
    assert.equal(query.rideStatus, status.SEARCHING_DRIVER);
    assert.deepEqual(query.targetDriver.$in, [null, 'free']);
    assert.equal(query.rejectedDrivers.$ne, 'free');
    return {
      select() { return this; },
      sort() { return this; },
      populate: async () => [{ bookingId: 'offer', vehicleType: 'Sedan' }],
    };
  });
  assert.equal((await invoke(getAvailableRides, 'busy')).blockedByActiveRide, true);
  assert.deepEqual((await invoke(getAvailableRides, 'free')).rides, [{ bookingId: 'offer', vehicleType: 'Sedan' }]);
});

test('driver details allow only own rides or eligible unassigned offers', async t => {
  t.mock.method(Booking, 'findOne', query => {
    assert.equal(query.bookingId, 'CAB-1');
    const [own, offer] = query.$or;
    assert.equal(own.driver, 'second');
    assert.equal(offer.driver, null);
    assert.equal(offer.rideStatus, status.SEARCHING_DRIVER);
    assert.equal(offer.rejectedDrivers.$ne, 'second');
    assert.deepEqual(offer.targetDriver.$in, [null, 'second']);
    assert.ok(offer.createdAt.$gte instanceof Date);
    return { select() { return this; }, populate() { return this; }, then(resolve) { resolve(null); } };
  });
  await assert.rejects(invoke(getRideDetails, 'second'), { statusCode: 404 });
});
