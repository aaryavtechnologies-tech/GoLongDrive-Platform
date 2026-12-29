const crypto = require('crypto');
const Driver = require('../models/Driver.model');
const { DRIVER_STATUS, ONLINE_STATUS, AVAILABILITY_STATUS } = require('../utils/constants');
const { normaliseVehicleType } = require('./booking.service');

const MAX_AGE_MS = 90 * 1000;
const TOKEN_WINDOW_MS = 5 * 60 * 1000;
const baseQuery = () => ({
  driverStatus: DRIVER_STATUS.APPROVED,
  onlineStatus: ONLINE_STATUS.ONLINE,
  availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
  isActive: true,
  'currentLocation.updatedAt': { $gte: new Date(Date.now() - MAX_AGE_MS) },
  'currentLocation.lat': { $ne: null },
  'currentLocation.lng': { $ne: null },
});

const validPoint = (lat, lng) => Number.isFinite(lat) && Number.isFinite(lng) &&
  lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180;

const distanceKm = (aLat, aLng, bLat, bLng) => {
  const rad = v => v * Math.PI / 180;
  const dLat = rad(bLat - aLat);
  const dLng = rad(bLng - aLng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(aLat)) *
    Math.cos(rad(bLat)) * Math.sin(dLng / 2) ** 2;
  return 6371 * 2 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
};

const categoryFor = raw => normaliseVehicleType(raw).toLowerCase() === 'auto' ? 'Auto' : 'Car';
const matchesType = (raw, type) => !type || type.toLowerCase() === 'all' ||
  (type.toLowerCase() === 'car' ? categoryFor(raw) === 'Car' :
    normaliseVehicleType(raw).toLowerCase() === normaliseVehicleType(type).toLowerCase());

const temporaryId = (driverId, customerId, window = Math.floor(Date.now() / TOKEN_WINDOW_MS)) =>
  crypto.createHmac('sha256', process.env.JWT_SECRET)
    .update(`${customerId}:${driverId}:${window}`).digest('hex').slice(0, 24);

const nearbyDrivers = async ({ lat, lng, vehicleType, radiusKm = 20, customerId, limit = 20 }) => {
  if (!validPoint(lat, lng)) return [];
  const drivers = await Driver.find(baseQuery()).select('_id vehicle.type currentLocation').lean();
  return drivers.flatMap(driver => {
    const location = driver.currentLocation || {};
    if (location.lat == null || location.lng == null) return [];
    const dLat = Number(location.lat);
    const dLng = Number(location.lng);
    if (!validPoint(dLat, dLng) || !matchesType(driver.vehicle?.type, vehicleType)) return [];
    const distance = distanceKm(lat, lng, dLat, dLng);
    if (distance > radiusKm) return [];
    return [{
      id: temporaryId(driver._id, customerId),
      lat: dLat, lng: dLng,
      heading: Number(location.heading) || 0,
      vehicleType: normaliseVehicleType(driver.vehicle?.type),
      distance,
      driverId: driver._id,
    }];
  }).sort((a, b) => a.distance - b.distance).slice(0, limit);
};

const resolveTemporaryId = async ({ id, customerId, lat, lng, vehicleType }) => {
  if (!/^[a-f0-9]{24}$/.test(String(id || ''))) return null;
  const candidates = await nearbyDrivers({ lat, lng, vehicleType, customerId, limit: 100 });
  const window = Math.floor(Date.now() / TOKEN_WINDOW_MS);
  const found = candidates.find(driver =>
    driver.id === id || temporaryId(driver.driverId, customerId, window - 1) === id);
  return found?.driverId || null;
};

module.exports = { nearbyDrivers, resolveTemporaryId, temporaryId, validPoint, distanceKm, MAX_AGE_MS };
