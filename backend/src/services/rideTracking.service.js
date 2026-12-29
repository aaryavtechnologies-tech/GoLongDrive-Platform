const Booking = require('../models/Booking.model');
const Driver = require('../models/Driver.model');
const { RIDE_STATUS } = require('../utils/constants');
const socket = require('../config/socket');

const TRACKING_STATUSES = [
  RIDE_STATUS.DRIVER_ACCEPTED,
  RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING,
  RIDE_STATUS.DRIVER_ARRIVED, RIDE_STATUS.TRIP_STARTED,
];

const validCoordinates = (lat, lng) => Number.isFinite(lat) && Number.isFinite(lng) &&
  lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180 && !(lat === 0 && lng === 0);

const distanceMeters = (a, b) => {
  const rad = n => n * Math.PI / 180;
  const dLat = rad(b.lat - a.lat);
  const dLng = rad(b.lng - a.lng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) *
    Math.cos(rad(b.lat)) * Math.sin(dLng / 2) ** 2;
  return 12742000 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
};

const rideQuery = (bookingId, driverId) => ({
  ...(/^[a-f0-9]{24}$/i.test(bookingId) ? { _id: bookingId } : { bookingId }),
  driver: driverId,
  rideStatus: { $in: TRACKING_STATUSES },
});

async function saveRideLocation({ bookingId, driverId, latitude, longitude,
  heading = 0, accuracy, timestamp }) {
  const lat = Number(latitude);
  const lng = Number(longitude);
  const precision = Number(accuracy);
  const observedAt = new Date(timestamp);
  const now = Date.now();
  if (!validCoordinates(lat, lng) || !Number.isFinite(precision) ||
      precision < 0 || precision > 100 || !Number.isFinite(observedAt.getTime()) ||
      observedAt.getTime() < now - 60000 || observedAt.getTime() > now + 5000) return null;

  const ride = await Booking.findOne(rideQuery(bookingId, driverId))
    .select('_id bookingId customer driver rideStatus pickupLat pickupLng').lean();
  if (!ride) return null;
  const previous = await Driver.findById(driverId).select('currentLocation').lean();
  const old = previous?.currentLocation;
  if (old?.updatedAt && new Date(old.updatedAt) >= observedAt) return null;
  if (old?.updatedAt && Number.isFinite(old.accuracy) && old.accuracy <= 100 &&
      validCoordinates(old.lat, old.lng)) {
    const elapsed = (observedAt - new Date(old.updatedAt)) / 1000;
    if (elapsed > 0 && distanceMeters(old, { lat, lng }) > elapsed * 65 + 150) return null;
  }
  const location = { lat, lng, heading: Number.isFinite(Number(heading))
    ? ((Number(heading) % 360) + 360) % 360 : 0,
    accuracy: precision, updatedAt: observedAt };
  const updated = await Driver.updateOne({ _id: driverId,
    $or: [{ 'currentLocation.updatedAt': { $lt: observedAt } },
      { 'currentLocation.updatedAt': null }] }, { $set: { currentLocation: location } });
  if (!updated.modifiedCount) return null;
  // A cancellation or reassignment may have raced the location write.
  if (!await Booking.exists(rideQuery(bookingId, driverId))) return null;
  const payload = { bookingId: ride.bookingId, latitude: lat, longitude: lng,
    heading: location.heading, accuracy: precision, timestamp: observedAt.toISOString() };
  try { socket.getIO().to(`customer:${ride.customer}`).emit('driver:location', payload); } catch (_) {}
  if (precision <= 50 && validCoordinates(ride.pickupLat, ride.pickupLng) &&
      ride.rideStatus !== RIDE_STATUS.DRIVER_ARRIVED &&
      ride.rideStatus !== RIDE_STATUS.TRIP_STARTED &&
      distanceMeters({ lat, lng }, { lat: ride.pickupLat, lng: ride.pickupLng }) <= 500) {
    const marked = await Booking.updateOne({ _id: ride._id, driver: driverId,
      rideStatus: { $in: [RIDE_STATUS.DRIVER_ACCEPTED,
        RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING] },
      arrivalNotifiedAt: { $exists: false } },
    { $set: { arrivalNotifiedAt: new Date() } });
    if (marked.modifiedCount) {
      require('./push.service').pushRide('customer', ride.customer, 'arriving', ride.bookingId);
    }
  }
  return payload;
}

module.exports = { TRACKING_STATUSES, saveRideLocation, validCoordinates, distanceMeters };
