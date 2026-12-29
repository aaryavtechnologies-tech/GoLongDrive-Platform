const { applicationDefault, initializeApp, getApps } = require('firebase-admin/app');
const { getMessaging } = require('firebase-admin/messaging');
const PushDevice = require('../models/PushDevice.model');

const messages = {
  offer: ['New ride request', 'Open GoLongDrive Driver to review the request.'],
  taken: ['Ride no longer available', 'Someone already accepted this ride.'],
  assigned: ['Ride assigned', 'Open My Rides for the latest trip details.'],
  accepted: ['Driver accepted', 'Your driver has accepted the ride.'],
  arrived: ['Driver arrived', 'Your driver is at the pickup point.'],
  arriving: ['Driver arriving soon', 'Your driver is close to your pickup point.'],
  started: ['Trip started', 'Open GoLongDrive to follow your trip.'],
  payment: ['Trip ended', 'Open your ride to review payment.'],
  paid: ['Payment confirmed', 'Open GoLongDrive for the payment details.'],
  completed: ['Trip completed', 'Your trip summary is ready.'],
  cancelled: ['Ride cancelled', 'Open My Rides for the latest status.'],
  unavailable: ['No driver available', 'Open the app to try again.'],
  approved: ['Driver account approved', 'Open GoLongDrive Driver to get started.'],
  account: ['Driver account updated', 'Open your profile to review your status.'],
};

function payload(event, bookingId, notice, role) {
  const [title, body] = notice || messages[event];
  const seconds = event === 'offer' ? 600 : event === 'tip' ? 7200 : 3600;
  const tag = bookingId ? 'ride-' + bookingId : undefined;
  const isTip = event === 'tip';
  // Driver ride events are handled by the native Android receiver. A visible
  // FCM notification here would sound even when the phone is locked.
  const nativeDriverEvent = role === 'driver' && ['offer', 'taken', 'cancelled'].includes(event);
  return {
    ...(!nativeDriverEvent ? { notification: { title, body } } : {}),
    data: { event, ...(bookingId ? { bookingId: String(bookingId) } : {}) },
    android: {
      priority: isTip ? 'normal' : 'high', ttl: seconds * 1000,
      ...(!nativeDriverEvent ? { notification: { channelId: isTip ? 'golongdrive_tips' :
        event === 'offer' ? 'golongdrive_ride_requests_v2' : 'golongdrive_updates',
        sound: event === 'offer' ? 'ride_request' : 'default',
        visibility: 'private', tag: isTip ? 'customer-hourly-tip' : tag } } : {}),
    },
    apns: {
      headers: { 'apns-push-type': 'alert', 'apns-priority': '10',
        'apns-expiration': String(Math.floor(Date.now()/1000) + seconds),
        ...(tag ? { 'apns-collapse-id': tag } : {}) },
      payload: { aps: { alert: { title, body }, sound: 'default',
        ...(nativeDriverEvent && event === 'offer' ? { category: 'RIDE_OFFER' } : {}) } },
    },
  };
}

function messaging() {
  const projectId = process.env.FIREBASE_PROJECT_ID?.trim();
  const name = 'golongdrive-push';
  const app = getApps().find(item => item.name === name) ||
    initializeApp({ ...(projectId ? { projectId } : {}), credential: applicationDefault() }, name);
  return getMessaging(app);
}

async function deliver(client, devices, message) {
  const result = await client.sendEachForMulticast({
    ...message, tokens: devices.map(device => device.token),
  });
  const expired = [];
  let delivered = 0;
  let failed = 0;
  for (const [index, response] of result.responses.entries()) {
    if (response.success) {
      delivered++;
      continue;
    }
    failed++;
    const code = response.error?.code;
    if (['messaging/registration-token-not-registered', 'messaging/invalid-registration-token'].includes(code)) {
      const { _id, userId, token } = devices[index];
      expired.push({ _id, userId, token });
    } else {
      console.warn('FCM delivery failed', code || 'unknown');
    }
  }
  if (expired.length) await PushDevice.deleteMany({ $or: expired });
  return { attempted: devices.length, delivered, failed };
}

async function dispatch(role, ids, event, bookingId, notice, provider = messaging) {
  try {
    const client = provider();
    if (!client || !['driver', 'customer'].includes(role)) return false;
    const filter = { role };
    if (ids !== null) {
      const recipients = [ids].flat().filter(Boolean).map(id => id._id || id);
      if (!recipients.length) return false;
      filter.userId = { $in: recipients };
    } else if (!['broadcast', 'tip'].includes(event)) return false;
    const message = payload(event, bookingId, notice, role);
    const cursor = PushDevice.find(filter).select('token userId').lean().cursor();
    const totals = { attempted: 0, delivered: 0, failed: 0 };
    await cursor.eachAsync(async batch => {
      const result = await deliver(client, batch, message);
      for (const key of Object.keys(totals)) totals[key] += result[key];
    }, { batchSize: 500 });
    if (event === 'tip') {
      console.info('Customer Tip FCM result', totals);
      if (totals.delivered === 0) return false;
    }
    // If every recipient failed, allow the scheduled job to retry this slot.
    if (totals.attempted > 0 && totals.delivered === 0) return false;
    return true;
  } catch (err) {
    // A provider outage must never roll back an accepted ride or payment.
    console.warn('FCM dispatch failed', err.code || err.name);
    return false;
  }
}

function pushRide(role, ids, event, bookingId, notice) {
  if (ids == null) return;
  void dispatch(role, ids, event, bookingId, notice);
}

function broadcast(role, title, body) {
  void dispatch(role, null, 'broadcast', null, [title, body]);
}

function pushNotice(role, userId, title) {
  if (userId == null) return;
  void dispatch(role, userId, 'broadcast', null, [title, 'Open GoLongDrive to view your notification.']);
}

module.exports = { pushRide, pushNotice, broadcast, deliver, payload, dispatch };
