// src/controllers/cityRide.controller.js

const Booking = require('../models/Booking.model');
const Customer = require('../models/Customer.model');
const Driver = require('../models/Driver.model');
const VehicleType = require('../models/VehicleType.model');
const mapsService = require('../services/maps.service');
const {
  generateBookingId,
  addTimelineEntry,
  emitBookingEvent,
  broadcastRideRequest,
  normaliseVehicleType,
} = require('../services/booking.service');
const { sendNotification } = require('../services/notification.service');
const { sendSuccess } = require('../helpers/response.helper');
const ApiError = require('../utils/ApiError');
const asyncHandler = require('../utils/asyncHandler');
const {
  RIDE_STATUS,
  PAYMENT_STATUS,
  PAYMENT_METHODS,
  DRIVER_STATUS,
  ONLINE_STATUS,
  AVAILABILITY_STATUS,
} = require('../utils/constants');

const getBookingQuery = (idParam) => {
  const isObjectId = /^[a-fA-F0-9]{24}$/.test(idParam);
  return isObjectId ? { _id: idParam } : { bookingId: idParam };
};

const haversineKm = (lat1, lng1, lat2, lng2) => {
  const toRad = (v) => (v * Math.PI) / 180;
  const R = 6371;
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(lng2 - lng1);
  const a =
    Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) * Math.sin(dLng / 2);
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
};

const CITY_VEHICLE_TIERS = [
  {
    id: 'Auto',
    name: 'Auto',
    subtitle: 'Quick 3-wheeler · Beat traffic',
    category: 'Auto',
    seats: 3,
    baseFare: 25,
    perKm: 10,
    minFare: 35,
  },
  {
    id: 'Hatchback',
    name: 'Mini Car',
    subtitle: 'Affordable AC hatchback',
    category: 'Car',
    seats: 4,
    baseFare: 40,
    perKm: 13,
    minFare: 60,
  },
  {
    id: 'Sedan',
    name: 'Sedan',
    subtitle: 'Comfortable city sedan',
    category: 'Car',
    seats: 4,
    baseFare: 50,
    perKm: 15,
    minFare: 80,
  },
  {
    id: 'SUV',
    name: 'SUV',
    subtitle: 'Spacious 6-seater AC cab',
    category: 'Car',
    seats: 6,
    baseFare: 70,
    perKm: 19,
    minFare: 110,
  },
];

const computeCityFares = async (distanceKm) => {
  const dbVehicles = await VehicleType.find({ isActive: true }).lean();
  const dbMap = new Map();
  dbVehicles.forEach((v) => {
    dbMap.set(normaliseVehicleType(v.name).toLowerCase(), v);
  });

  return CITY_VEHICLE_TIERS.map((tier) => {
    const dbMatch = dbMap.get(normaliseVehicleType(tier.id).toLowerCase());
    const perKm = dbMatch && dbMatch.pricePerKm > 0 && dbMatch.pricePerKm < 40
      ? dbMatch.pricePerKm
      : tier.perKm;
    const rawTotal = tier.baseFare + distanceKm * perKm;
    const fare = Math.max(tier.minFare, Math.round(rawTotal));
    return {
      id: tier.id,
      name: tier.name,
      subtitle: tier.subtitle,
      category: tier.category,
      seats: tier.seats,
      baseFare: tier.baseFare,
      perKm,
      distanceCharge: Math.round(distanceKm * perKm),
      fare,
      advanceAmount: 0, // Zero advance payment for city rides
    };
  });
};

/**
 * GET /api/v1/city-rides/nearby-drivers
 * Returns nearby online & available drivers for map display and direct driver selection.
 */
const getNearbyDrivers = asyncHandler(async (req, res) => {
  const { lat, lng, radiusKm = 20, vehicleType } = req.query;
  const userLat = lat != null ? parseFloat(lat) : null;
  const userLng = lng != null ? parseFloat(lng) : null;
  const maxRadius = parseFloat(radiusKm) || 20;

  const onlineDrivers = await Driver.find({
    driverStatus: DRIVER_STATUS.APPROVED,
    onlineStatus: ONLINE_STATUS.ONLINE,
    availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
    isActive: true,
  })
    .select('fullName phoneNumber profileImage vehicle currentLocation address')
    .lean();

  const filterNormalised = vehicleType ? normaliseVehicleType(vehicleType).toLowerCase() : null;

  const formatted = [];
  onlineDrivers.forEach((d, idx) => {
    const rawType = d.vehicle?.type || 'Sedan';
    const normType = normaliseVehicleType(rawType);
    if (filterNormalised && filterNormalised !== 'all') {
      if (filterNormalised === 'car') {
        if (normType.toLowerCase() === 'auto') return;
      } else if (normType.toLowerCase() !== filterNormalised) {
        return;
      }
    }

    const hasLiveGps = Boolean(d.currentLocation?.lat != null && d.currentLocation?.lng != null);
    let dLat = hasLiveGps ? Number(d.currentLocation.lat) : null;
    let dLng = hasLiveGps ? Number(d.currentLocation.lng) : null;
    let distKm = 1.5;

    if (userLat != null && userLng != null) {
      if (hasLiveGps) {
        distKm = Number(haversineKm(userLat, userLng, dLat, dLng).toFixed(2));
        if (distKm > maxRadius) return;
      } else {
        // Place online driver without recent GPS slightly near pickup so testing without hardware GPS still works
        const angle = ((idx * 137.5) % 360) * (Math.PI / 180);
        const offsetDeg = 0.008 + (idx % 4) * 0.004;
        dLat = userLat + Math.cos(angle) * offsetDeg;
        dLng = userLng + Math.sin(angle) * offsetDeg;
        distKm = Number(haversineKm(userLat, userLng, dLat, dLng).toFixed(2));
      }
    }

    const etaMin = Math.max(2, Math.round(distKm * 2.5));
    const category = normType.toLowerCase() === 'auto' ? 'Auto' : 'Car';

    formatted.push({
      id: d._id.toString(),
      fullName: d.fullName,
      phoneNumber: d.phoneNumber,
      profileImage: d.profileImage || null,
      rating: 4.8,
      vehicleType: normType,
      rawVehicleType: rawType,
      category,
      vehicleBrand: d.vehicle?.brand || (category === 'Auto' ? 'Bajaj' : 'Maruti'),
      vehicleModel: d.vehicle?.model || normType,
      registrationNumber: d.vehicle?.registrationNumber || 'GJ 01 XX 0000',
      lat: dLat,
      lng: dLng,
      heading: d.currentLocation?.heading || 0,
      distanceKm: distKm,
      etaMin,
      hasLiveGps,
    });
  });

  formatted.sort((a, b) => a.distanceKm - b.distanceKm);

  return sendSuccess(res, 200, 'Nearby drivers fetched', {
    drivers: formatted,
    count: formatted.length,
  });
});

/**
 * POST /api/v1/city-rides/estimate
 * Computes route polyline, distance, ETA, and short-ride fares for Auto & Cars (0 advance).
 */
const estimateCityRide = asyncHandler(async (req, res) => {
  const {
    pickupAddress,
    dropAddress,
    pickupLat,
    pickupLng,
    destinationLat,
    destinationLng,
  } = req.body;

  if (pickupLat == null || pickupLng == null || destinationLat == null || destinationLng == null) {
    throw ApiError.badRequest('pickupLat, pickupLng, destinationLat, and destinationLng are required');
  }

  const pLat = Number(pickupLat);
  const pLng = Number(pickupLng);
  const dLat = Number(destinationLat);
  const dLng = Number(destinationLng);

  const straightKm = haversineKm(pLat, pLng, dLat, dLng);
  let route = await mapsService.getRoute(pLat, pLng, dLat, dLng);

  // Guard against unconfigured Maps fallback returning 100 km for a 3 km city trip
  let distanceKm = Number(route?.distanceValueKm || 0);
  let durationSec = Number(route?.durationValueSec || 0);
  let distanceText = route?.distanceText || '';
  let durationText = route?.durationText || '';
  const polyline = route?.polyline || '';

  if (distanceKm <= 0 || (straightKm < 50 && distanceKm === 100 && polyline === 'a~|gFnqxpH~_@yf@')) {
    distanceKm = Math.max(0.8, Number((straightKm * 1.28).toFixed(1)));
    const mins = Math.max(4, Math.round(distanceKm * 2.6));
    durationSec = mins * 60;
    distanceText = `${distanceKm} km`;
    durationText = `${mins} mins`;
  }

  const vehicles = await computeCityFares(distanceKm);

  return sendSuccess(res, 200, 'City ride estimate calculated', {
    pickup: { address: pickupAddress || 'Pickup', lat: pLat, lng: pLng },
    destination: { address: dropAddress || 'Destination', lat: dLat, lng: dLng },
    route: {
      distanceValueKm: distanceKm,
      distanceText: distanceText || `${distanceKm} km`,
      durationValueSec: durationSec,
      durationMin: Math.max(1, Math.round(durationSec / 60)),
      durationText: durationText || `${Math.max(1, Math.round(durationSec / 60))} mins`,
      polyline,
    },
    vehicles,
  });
});

/**
 * POST /api/v1/city-rides/book
 * Books a real-time short-distance city ride with ₹0 advance payment and OTP verification.
 */
const bookCityRide = asyncHandler(async (req, res) => {
  const customerId = req.user._id;
  const {
    pickupAddress,
    dropAddress,
    pickupLat,
    pickupLng,
    destinationLat,
    destinationLng,
    vehicleType = 'Sedan',
    selectedDriverId,
    paymentMethod = 'Cash',
    estimatedDistance,
    estimatedDuration,
    estimatedFare,
  } = req.body;

  if (!pickupAddress || !dropAddress) {
    throw ApiError.badRequest('Pickup and drop addresses are required');
  }

  const pLat = pickupLat != null ? Number(pickupLat) : null;
  const pLng = pickupLng != null ? Number(pickupLng) : null;
  const dLat = destinationLat != null ? Number(destinationLat) : null;
  const dLng = destinationLng != null ? Number(destinationLng) : null;

  let distKm = Number(estimatedDistance || 0);
  let durMin = Number(estimatedDuration || 0);

  if (distKm <= 0 && pLat != null && pLng != null && dLat != null && dLng != null) {
    const straight = haversineKm(pLat, pLng, dLat, dLng);
    distKm = Math.max(0.8, Number((straight * 1.28).toFixed(1)));
    durMin = Math.max(4, Math.round(distKm * 2.6));
  }
  if (distKm <= 0) distKm = 3.5;
  if (durMin <= 0) durMin = 12;

  const fares = await computeCityFares(distKm);
  const normReq = normaliseVehicleType(vehicleType).toLowerCase();
  const matchedTier =
    fares.find((f) => normaliseVehicleType(f.id).toLowerCase() === normReq || f.name.toLowerCase() === normReq) ||
    fares[2];

  const finalCityFare =
    estimatedFare && Number(estimatedFare) > 0 ? Math.round(Number(estimatedFare)) : matchedTier.fare;

  // Generate 4-digit OTP for ride start verification
  const rideOtp = String(Math.floor(1000 + Math.random() * 9000));

  // Ensure customer also has a permanent ridePin fallback
  const customerDoc = await Customer.findById(customerId);
  if (customerDoc && !customerDoc.ridePin) {
    customerDoc.ridePin = rideOtp;
    await customerDoc.save({ validateBeforeSave: false });
  }

  const bookingIdStr = await generateBookingId();
  const now = new Date();
  const timeStr = `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;

  const booking = await Booking.create({
    bookingId: bookingIdStr,
    customer: customerId,
    bookingType: 'local',
    isShortRide: true,
    tripType: 'City Ride',
    pickupAddress,
    pickupCity: 'City',
    pickupState: 'IN',
    pickupPincode: '000000',
    dropAddress,
    dropCity: 'City',
    dropState: 'IN',
    dropPincode: '000000',
    pickupDate: now,
    pickupTime: timeStr,
    vehicleType: matchedTier.id,
    numberOfPassengers: 1,
    numberOfBags: 0,
    estimatedDistance: distKm,
    estimatedDuration: durMin,
    baseFare: matchedTier.baseFare,
    distanceCharge: matchedTier.distanceCharge,
    pricePerKm: matchedTier.perKm,
    estimatedFare: finalCityFare,
    finalFare: finalCityFare,
    advanceAmount: 0,
    remainingAmount: finalCityFare,
    paymentMethod: paymentMethod === 'Online' ? PAYMENT_METHODS.ONLINE : PAYMENT_METHODS.CASH,
    paymentStatus: PAYMENT_STATUS.PENDING,
    rideStatus: RIDE_STATUS.SEARCHING_DRIVER,
    rideOtp,
    targetDriver: selectedDriverId || null,
    pickupLat: pLat,
    pickupLng: pLng,
    destinationLat: dLat,
    destinationLng: dLng,
  });

  await addTimelineEntry(
    booking._id,
    'City Ride Requested',
    customerId,
    selectedDriverId
      ? `Customer requested city ride (${matchedTier.name}) with selected driver ${selectedDriverId}`
      : `Customer requested city ride (${matchedTier.name}) nearby`
  );

  // Save in-app notification for targeted driver if selected
  if (selectedDriverId) {
    sendNotification({
      userId: selectedDriverId,
      userType: 'Driver',
      title: 'New City Ride Request!',
      message: `Pickup: ${pickupAddress} → ${dropAddress} (₹${finalCityFare})`,
      notificationType: 'Booking Created',
    }).catch(() => {});
  }

  emitBookingEvent('booking:created', {
    bookingId: booking.bookingId,
    status: booking.rideStatus,
    bookingType: 'local',
    isShortRide: true,
  });

  // Trigger real-time driver delivery (targeted or broadcast)
  broadcastRideRequest(booking._id).catch((err) =>
    console.error('City ride broadcast error:', err)
  );

  return sendSuccess(res, 201, 'City ride requested successfully', { booking });
});

/**
 * GET /api/v1/city-rides/current
 * Returns active city ride for customer (including OTP & driver live coordinates).
 */
const getCurrentCityRide = asyncHandler(async (req, res) => {
  const customerId = req.user._id;
  const fourHoursAgo = new Date(Date.now() - 4 * 60 * 60 * 1000);

  const ride = await Booking.findOne({
    customer: customerId,
    $or: [{ isShortRide: true }, { tripType: 'City Ride' }, { bookingType: 'local' }],
    rideStatus: {
      $in: [
        RIDE_STATUS.SEARCHING_DRIVER,
        RIDE_STATUS.DRIVER_ASSIGNED,
        RIDE_STATUS.DRIVER_ACCEPTED,
        RIDE_STATUS.CONFIRMED,
        RIDE_STATUS.DRIVER_ARRIVING,
        RIDE_STATUS.DRIVER_ARRIVED,
        RIDE_STATUS.TRIP_STARTED,
        RIDE_STATUS.AWAITING_PAYMENT,
      ],
    },
    createdAt: { $gte: fourHoursAgo },
  })
    .sort({ createdAt: -1 })
    .populate('driver', 'fullName phoneNumber profileImage vehicle currentLocation rating')
    .populate('customer', 'fullName phoneNumber ridePin');

  return sendSuccess(res, 200, 'Current city ride fetched', { ride });
});

/**
 * POST /api/v1/city-rides/:id/select-driver
 * Retries/redirects a searching city ride to another driver (or broadcasts if driverId is omitted).
 */
const selectCityDriver = asyncHandler(async (req, res) => {
  const customerId = req.user._id;
  const { driverId } = req.body;

  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), customer: customerId });
  if (!booking) throw ApiError.notFound('City ride not found');

  if (booking.rideStatus !== RIDE_STATUS.SEARCHING_DRIVER && booking.rideStatus !== RIDE_STATUS.PENDING) {
    throw ApiError.badRequest(`Cannot change driver in status ${booking.rideStatus}`);
  }

  booking.targetDriver = driverId || null;
  await booking.save();

  if (driverId) {
    sendNotification({
      userId: driverId,
      userType: 'Driver',
      title: 'New City Ride Request!',
      message: `Pickup: ${booking.pickupAddress} → ${booking.dropAddress} (₹${booking.estimatedFare})`,
      notificationType: 'Booking Created',
    }).catch(() => {});
  }

  broadcastRideRequest(booking._id).catch((err) =>
    console.error('selectCityDriver broadcast error:', err)
  );

  return sendSuccess(res, 200, driverId ? 'Request sent to selected driver' : 'Broadcasted to nearby drivers', {
    booking,
  });
});

/**
 * POST /api/v1/city-rides/:id/pay-cash
 * Customer chooses to pay the driver in Cash after trip completion.
 */
const selectCashPayment = asyncHandler(async (req, res) => {
  const customerId = req.user._id;
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), customer: customerId });
  if (!booking) throw ApiError.notFound('City ride not found');

  booking.paymentMethod = PAYMENT_METHODS.CASH;
  await booking.save();

  await addTimelineEntry(booking._id, 'Cash Payment Selected', customerId, `Customer opted to pay ₹${booking.finalFare || booking.estimatedFare} in Cash`);

  const { getDriverSocket, getIO } = require('../config/socket');
  try {
    const io = getIO();
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      paymentMethod: 'Cash',
      amount: booking.finalFare || booking.estimatedFare,
    };
    if (booking.driver) {
      const driverSock = getDriverSocket(booking.driver);
      if (driverSock) {
        io.to(driverSock).emit('city:payment_mode_selected', payload);
      }
    }
    io.to(`ride:${booking.bookingId}`).emit('city:payment_mode_selected', payload);
    io.to(`ride:${booking._id}`).emit('city:payment_mode_selected', payload);
  } catch (err) {
    console.error('selectCashPayment socket error:', err.message);
  }

  return sendSuccess(res, 200, 'Cash payment mode selected. Please pay the driver directly.', { booking });
});

module.exports = {
  getNearbyDrivers,
  estimateCityRide,
  bookCityRide,
  getCurrentCityRide,
  selectCityDriver,
  selectCashPayment,
};
