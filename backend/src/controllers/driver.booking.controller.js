const { pushRide } = require('../services/push.service');
// src/controllers/driver.booking.controller.js

const Booking = require('../models/Booking.model');
const Driver = require('../models/Driver.model');
const { addTimelineEntry, emitBookingEvent, handleDriverRejection, clearAssignmentTimer, notifyCustomerDriverAssigned, notifyOtherDriversRideTaken, normaliseVehicleType } = require('../services/booking.service');
const { generateEarningRecord } = require('../services/earning.service');
const Payment = require('../models/Payment.model');
const { sendSuccess } = require('../helpers/response.helper');
const ApiError = require('../utils/ApiError');
const asyncHandler = require('../utils/asyncHandler');
const { RIDE_STATUS, ONLINE_STATUS, AVAILABILITY_STATUS, DRIVER_STATUS } = require('../utils/constants');

// Keep the rides that block acceptance visible in My Rides, including
// trips waiting for payment after the driver's day has rolled over.
const activeStatuses = [
  RIDE_STATUS.DRIVER_ACCEPTED, RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING,
  RIDE_STATUS.DRIVER_ARRIVED, RIDE_STATUS.TRIP_STARTED, RIDE_STATUS.AWAITING_PAYMENT,
];

const remainingRide = driver => Booking.exists({ driver, rideStatus: { $in: activeStatuses } });

const updateRideLocation = asyncHandler(async (req, res) => {
  const location = await require('../services/rideTracking.service').saveRideLocation({
    ...req.body, bookingId: req.params.id, driverId: req.user._id,
  });
  if (!location) throw ApiError.badRequest('Location is old, inaccurate, or ride is no longer active');
  return sendSuccess(res, 200, 'Ride location updated', { location });
});

const refreshAvailability = async driver => {
  const busy = await remainingRide(driver);
  await Driver.findByIdAndUpdate(driver, {
    availabilityStatus: busy ? AVAILABILITY_STATUS.BUSY : AVAILABILITY_STATUS.AVAILABLE,
  });
  require('../config/socket').notifyNearbyChanged();
};

// Open offers are distinct from a driver's personal booking history.
const openOffer = driverId => ({
  driver: null,
  rideStatus: RIDE_STATUS.SEARCHING_DRIVER,
  offerExpiresAt: { $gt: new Date() },
  rejectedDrivers: { $ne: driverId },
  targetDriver: { $in: [null, driverId] },
});

const getBookingQuery = (idParam) => {
  const isObjectId = /^[a-fA-F0-9]{24}$/.test(idParam);
  return isObjectId ? { _id: idParam } : { bookingId: idParam };
};

/**
 * @route   PATCH /api/driver/status
 * @access  Private (Driver)
 */
const toggleStatus = asyncHandler(async (req, res) => {
  const { onlineStatus, availabilityStatus } = req.body;
  const driver = await Driver.findById(req.user._id);

  if (onlineStatus) driver.onlineStatus = onlineStatus;
  if (availabilityStatus) driver.availabilityStatus = availabilityStatus;

  await driver.save();
  require('../config/socket').notifyNearbyChanged();
  
  emitBookingEvent('driver:status_changed', { driverId: driver._id, onlineStatus: driver.onlineStatus, availabilityStatus: driver.availabilityStatus });

  return sendSuccess(res, 200, 'Status updated', {
    onlineStatus: driver.onlineStatus,
    availabilityStatus: driver.availabilityStatus
  });
});

/**
 * @route   GET /api/driver/rides/current
 * @access  Private (Driver)
 */
const getCurrentRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const selected = req.query?.bookingId;
  if (selected !== undefined && (typeof selected !== 'string' || !selected.trim())) {
    throw ApiError.badRequest('Invalid booking ID');
  }
  const ride = await Booking.findOne({
    ...(selected ? getBookingQuery(selected) : {}),
    driver: driverId,
    rideStatus: { $in: [RIDE_STATUS.DRIVER_ASSIGNED, ...activeStatuses] }
  }).populate('customer', 'fullName phoneNumber ridePin profileImage');

  return sendSuccess(res, 200, 'Current ride fetched', { ride });
});

/**
 * @route   POST /api/driver/rides/:id/accept
 * @access  Private (Driver)
 */
const acceptRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const booking = await Booking.findOne(getBookingQuery(req.params.id));

  if (!booking) throw ApiError.notFound('Booking not found');

  const mine = booking.driver?.toString() === driverId.toString();
  const broadcast = booking.rideStatus === RIDE_STATUS.SEARCHING_DRIVER;
  const accepted = (ride) => sendSuccess(res, 200, 'Ride accepted successfully', { booking: ride });
  if (mine && booking.rideStatus === RIDE_STATUS.DRIVER_ACCEPTED) return accepted(booking);
  if (!broadcast && !(mine && booking.rideStatus === RIDE_STATUS.DRIVER_ASSIGNED)) {
    throw ApiError.conflict('This ride is no longer available.');
  }
  if (broadcast && (!booking.offerExpiresAt || booking.offerExpiresAt <= new Date())) {
    throw ApiError.conflict('This ride request has expired.');
  }

  const active = await Booking.exists({
    driver: driverId,
    _id: { $ne: booking._id },
    rideStatus: { $in: activeStatuses },
  });
  if (active) throw ApiError.conflict('You already have an active ride. Open My Rides to finish it or check payment.');

  if (broadcast) {
    const driver = await Driver.findById(driverId)
      .select('driverStatus onlineStatus availabilityStatus vehicle.type');
    if (!driver || driver.driverStatus !== DRIVER_STATUS.APPROVED ||
        driver.onlineStatus !== ONLINE_STATUS.ONLINE ||
        driver.availabilityStatus !== AVAILABILITY_STATUS.AVAILABLE) {
      throw ApiError.conflict('Go online and become available to accept a ride.');
    }
    if (!booking.targetDriver &&
        normaliseVehicleType(driver.vehicle?.type) !== normaliseVehicleType(booking.vehicleType)) {
      throw ApiError.conflict('This ride is for a different vehicle type.');
    }
  }

  const now = new Date();
  const changes = { driver: driverId, rideStatus: RIDE_STATUS.DRIVER_ACCEPTED, acceptedAt: now };
  if (broadcast) changes.assignedAt = now;
  else if (booking.assignedAt) changes.driverResponseTime = now - booking.assignedAt;

  // Check eligibility again at the write, including targeted city requests.
  const eligibility = broadcast
    ? openOffer(driverId)
    : { driver: driverId };
  const ride = await Booking.findOneAndUpdate(
    { _id: booking._id, rideStatus: booking.rideStatus, ...eligibility },
    { $set: changes },
    { new: true }
  );
  if (!ride) {
    const retry = await Booking.findOne({ _id: booking._id, driver: driverId, rideStatus: RIDE_STATUS.DRIVER_ACCEPTED });
    if (retry) return accepted(retry);
    throw ApiError.conflict('This ride is no longer available.');
  }

  // The conditional claim above is the point at which all competing offers
  // become invalid. Notify them before slower timeline and customer work.
  const key = ride._id.toString();
  let recipients = global._broadcastMap?.get(key);
  if (!recipients?.length && broadcast) {
    try {
      const stored = await Booking.findById(ride._id)
        .select('+offeredDrivers').lean();
      recipients = stored?.offeredDrivers;
    } catch (error) {
      console.warn('Could not load ride alert recipients:', error.message);
    }
  }
  if (recipients?.length) notifyOtherDriversRideTaken(recipients, driverId, ride.bookingId);
  global._broadcastMap?.delete(key);

  clearAssignmentTimer(ride._id);
  await Driver.findByIdAndUpdate(driverId, { availabilityStatus: AVAILABILITY_STATUS.BUSY });
  require('../config/socket').notifyNearbyChanged();
  await addTimelineEntry(ride._id, 'Driver Accepted', driverId, broadcast ? 'Accepted broadcast ride' : 'Accepted assigned ride');
  pushRide('customer', ride.customer, 'accepted', ride.bookingId);
  if (ride.customer) await notifyCustomerDriverAssigned(ride.customer, ride, req.user);
  return accepted(ride);
});

/**
 * @route   POST /api/driver/rides/:id/reject
 * @access  Private (Driver)
 */
const rejectRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { reason } = req.body;
  
  // Handled by service to ensure logic reuse
  await handleDriverRejection(req.params.id, driverId, reason || 'Manually rejected by driver');
  
  return sendSuccess(res, 200, 'Ride rejected');
});

/**
 * @route   POST /api/driver/rides/:id/arrive
 * @access  Private (Driver)
 */
const arriveRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), driver: driverId }).populate('customer');

  if (!booking) throw ApiError.notFound('Booking not found');
  if (![RIDE_STATUS.DRIVER_ASSIGNED, RIDE_STATUS.DRIVER_ACCEPTED, RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING].includes(booking.rideStatus)) {
    throw ApiError.badRequest(`Cannot mark arrived. Current status is ${booking.rideStatus}`);
  }

  booking.rideStatus = RIDE_STATUS.DRIVER_ARRIVED;
  booking.arrivedAt = new Date();
  await booking.save();

  await addTimelineEntry(booking._id, 'Driver Arrived', driverId, 'Driver arrived at pickup location');
  
  // Real-time notification to customer
  const { getCustomerSocket, getIO } = require('../config/socket');
  try {
    const io = getIO();
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      message: 'Your driver has arrived at the pickup location!',
      ridePin: booking.rideOtp || booking.customer?.ridePin || '',
    };
    if (booking.customer) {
      const custId = booking.customer._id || booking.customer;
      const socketId = getCustomerSocket(custId);
      if (socketId) {
        io.to(socketId).emit('ride:driver_arrived', payload);
      }
    }
    io.to(`ride:${booking.bookingId}`).emit('ride:driver_arrived', payload);
    io.to(`ride:${booking._id}`).emit('ride:driver_arrived', payload);
  } catch (err) {
    console.error('Socket notification error on arrive:', err.message);
  }

  pushRide('customer', booking.customer, 'arrived', booking.bookingId);
  emitBookingEvent('ride:driver_arrived', { bookingId: booking.bookingId });

  return sendSuccess(res, 200, 'Driver arrived at pickup location', { booking });
});

/**
 * @route   POST /api/driver/rides/:id/start
 * @access  Private (Driver)
 */
const startRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { otp, pin, startLat, startLng } = req.body;
  const inputPin = otp || pin;
  
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), driver: driverId }).populate('customer');

  if (!booking) throw ApiError.notFound('Booking not found');
  if (![RIDE_STATUS.DRIVER_ASSIGNED, RIDE_STATUS.DRIVER_ACCEPTED, RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING, RIDE_STATUS.DRIVER_ARRIVED].includes(booking.rideStatus)) {
    throw ApiError.badRequest(`Cannot start trip. Current status is ${booking.rideStatus}`);
  }

  // Validate OTP against booking.rideOtp (city rides) or customer's ridePin
  if (!inputPin) {
    throw ApiError.badRequest('OTP (Ride PIN) is required to start the trip');
  }
  const expectedOtp = booking.rideOtp || booking.customer?.ridePin;
  if (expectedOtp && expectedOtp !== String(inputPin).trim()) {
    throw ApiError.badRequest('Invalid OTP. Please check with the passenger.');
  }

  booking.rideStatus = RIDE_STATUS.TRIP_STARTED;
  booking.startedAt = new Date();
  booking.rideStartedAt = new Date();
  if (startLat && startLng) {
    booking.startLocation = {
      coordinates: [Number(startLng), Number(startLat)],
    };
  }
  await booking.save();

  await addTimelineEntry(booking._id, 'Trip Started', driverId, 'Driver started the trip');

  try {
    const { getCustomerSocket, getIO } = require('../config/socket');
    const io = getIO();
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      message: 'Your journey has started!',
    };
    if (booking.customer) {
      const custId = booking.customer._id || booking.customer;
      const socketId = getCustomerSocket(custId);
      if (socketId) {
        io.to(socketId).emit('ride:started', payload);
      }
    }
    io.to(`ride:${booking.bookingId}`).emit('ride:started', payload);
    io.to(`ride:${booking._id}`).emit('ride:started', payload);
  } catch (err) {
    console.error('Socket error on start ride:', err.message);
  }

  pushRide('customer', booking.customer, 'started', booking.bookingId);
  emitBookingEvent('ride:started', { bookingId: booking.bookingId });

  return sendSuccess(res, 200, 'Trip started', { booking });
});

/**
 * @route   POST /api/driver/rides/:id/end
 * @access  Private (Driver)
 */
const endRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { actualDistance, actualDuration, finalFare } = req.body;
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), driver: driverId }).populate('customer');

  if (!booking) throw ApiError.notFound('Booking not found');
  if (booking.rideStatus !== RIDE_STATUS.TRIP_STARTED) {
    throw ApiError.badRequest('Cannot end trip. Trip is not currently in progress.');
  }

  if (actualDistance) booking.actualDistance = Number(actualDistance);
  if (actualDuration) booking.actualDuration = Number(actualDuration);
  
  if (finalFare && Number(finalFare) > 0) {
    booking.finalFare = Math.round(Number(finalFare));
  } else if (booking.actualDistance > 0 && booking.pricePerKm > 0) {
    booking.finalFare = Math.round(booking.baseFare + (booking.actualDistance * booking.pricePerKm));
  } else {
    booking.finalFare = booking.finalFare || booking.estimatedFare;
  }

  booking.rideStatus = RIDE_STATUS.AWAITING_PAYMENT;
  booking.rideCompletedAt = new Date();
  await booking.save();

  await addTimelineEntry(booking._id, 'Awaiting Payment', driverId, `Driver ended the trip. Final fare: ₹${booking.finalFare}`);

  try {
    const { getCustomerSocket, getIO } = require('../config/socket');
    const io = getIO();
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      finalFare: booking.finalFare,
      actualDistance: booking.actualDistance,
      actualDuration: booking.actualDuration,
    };
    if (booking.customer) {
      const custId = booking.customer._id || booking.customer;
      const socketId = getCustomerSocket(custId);
      if (socketId) {
        io.to(socketId).emit('ride:awaiting_payment', payload);
      }
    }
    io.to(`ride:${booking.bookingId}`).emit('ride:awaiting_payment', payload);
    io.to(`ride:${booking._id}`).emit('ride:awaiting_payment', payload);
  } catch (err) {
    console.error('Socket error on end ride:', err.message);
  }

  pushRide('customer', booking.customer, 'payment', booking.bookingId);
  emitBookingEvent('ride:awaiting_payment', {
    bookingId: booking.bookingId,
    finalFare: booking.finalFare,
    actualDistance: booking.actualDistance,
  });

  return sendSuccess(res, 200, 'Trip ended, awaiting payment', { booking });
});

/**
 * @route   POST /api/driver/rides/:id/complete
 * @access  Private (Driver)
 */
const completeRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { otp, pin, cashCollected } = req.body;
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), driver: driverId }).populate('customer');

  if (!booking) throw ApiError.notFound('Booking not found');
  if (booking.rideStatus !== RIDE_STATUS.AWAITING_PAYMENT && booking.rideStatus !== RIDE_STATUS.TRIP_STARTED) {
    throw ApiError.badRequest(`Cannot complete trip. Current status is ${booking.rideStatus}`);
  }

  const isCityOrShortRide = Boolean(
    booking.isShortRide ||
    booking.bookingType === 'local' ||
    booking.bookingType === 'city_ride' ||
    booking.tripType === 'City Ride'
  );

  // Check if payment is completed online via Razorpay OR cash collected for short/city rides
  let payment = await Payment.findOne({ booking: booking._id, paymentStatus: 'Paid' });
  if (!payment) {
    if (isCityOrShortRide && (cashCollected === true || cashCollected === 'true')) {
      const fare = booking.finalFare > 0 ? booking.finalFare : booking.estimatedFare;
      payment = await Payment.create({
        paymentId: `PAY-CASH-${Date.now()}-${Math.floor(1000 + Math.random() * 9000)}`,
        booking: booking._id,
        customer: booking.customer?._id || booking.customer,
        amount: fare,
        paymentMethod: 'Cash',
        paymentStatus: 'Paid',
        gatewayName: 'Cash',
        paymentDate: new Date(),
        notes: 'Cash collected directly by driver after city ride',
      });
      booking.paymentMethod = 'Cash';
      booking.paymentStatus = 'Paid';
    } else {
      throw ApiError.badRequest(
        isCityOrShortRide
          ? 'Payment has not been completed yet. Collect cash or wait for passenger to pay online.'
          : 'Payment has not been completed by the customer yet. Please wait for the passenger to complete payment via Razorpay.'
      );
    }
  } else {
    booking.paymentMethod = payment.paymentMethod;
    booking.paymentStatus = 'Paid';
  }

  booking.rideStatus = RIDE_STATUS.TRIP_COMPLETED;
  booking.completedAt = new Date();
  await booking.save();

  // Generate earning record
  const Setting = require('../models/Setting.model');
  const settings = await Setting.findOne();
  const feePercent = settings?.platformFeePercentage || 10;
  const fare = booking.finalFare > 0 ? booking.finalFare : booking.estimatedFare;
  const platformFee = fare * (feePercent / 100);
  
  await generateEarningRecord(booking, platformFee, booking.paymentMethod === 'Cash').catch(err => console.error('Earning error:', err));

  await refreshAvailability(driverId);

  await addTimelineEntry(booking._id, 'Trip Completed', driverId, 'Driver completed the trip');

  try {
    const { getCustomerSocket, getDriverSocket, getIO } = require('../config/socket');
    const io = getIO();
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      finalFare: booking.finalFare,
      paymentStatus: 'Paid',
    };
    if (booking.customer) {
      const custId = booking.customer._id || booking.customer;
      const socketId = getCustomerSocket(custId);
      if (socketId) {
        io.to(socketId).emit('payment:confirmed', { bookingId: booking.bookingId, amount: fare });
        io.to(socketId).emit('ride:completed', payload);
      }
    }
    const driverSock = getDriverSocket(driverId);
    if (driverSock) {
      io.to(driverSock).emit('ride:completed', payload);
    }
    io.to(`ride:${booking.bookingId}`).emit('ride:completed', payload);
    io.to(`ride:${booking._id}`).emit('ride:completed', payload);
  } catch (err) {
    console.error('Socket error on complete ride:', err.message);
  }

  pushRide('customer', booking.customer, 'completed', booking.bookingId);
  emitBookingEvent('ride:completed', { bookingId: booking.bookingId, _id: booking._id });

  return sendSuccess(res, 200, 'Trip completed', { booking });
});

/**
 * @route   POST /api/driver/rides/:id/cancel
 * @access  Private (Driver)
 */
const cancelRide = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { reason, details } = req.body;
  const booking = await Booking.findOne({ ...getBookingQuery(req.params.id), driver: driverId }).populate('customer');

  if (!booking) throw ApiError.notFound('Booking not found');
  if (booking.rideStatus === RIDE_STATUS.TRIP_COMPLETED || booking.rideStatus === RIDE_STATUS.AWAITING_PAYMENT || booking.rideStatus.includes('Cancelled')) {
    throw ApiError.badRequest(`Ride cannot be cancelled. Current status is ${booking.rideStatus}`);
  }

  const cancellationText = reason || 'Driver cancelled';
  booking.rideStatus = RIDE_STATUS.CANCELLED_BY_DRIVER;
  booking.cancelledAt = new Date();
  booking.cancelledBy = 'Driver';
  booking.cancellationReason = cancellationText;
  if (details) {
    booking.cancellationDetails = details;
  }
  await booking.save();

  await refreshAvailability(driverId);

  const timelineNote = details ? `${cancellationText} — Details: ${details}` : cancellationText;
  await addTimelineEntry(booking._id, 'Cancelled by Driver', driverId, timelineNote);

  // Real-time notification to customer and rooms
  const { getCustomerSocket, getIO } = require('../config/socket');
  try {
    const io = getIO();
    const cancelPayload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      cancelledBy: 'Driver',
      reason: cancellationText,
      details: details || '',
      status: RIDE_STATUS.CANCELLED_BY_DRIVER,
    };

    if (booking.customer) {
      const custId = (booking.customer._id || booking.customer).toString();
      const customerSockId = getCustomerSocket(custId);
      if (customerSockId) {
        io.to(customerSockId).emit('ride:cancelled', cancelPayload);
        io.to(customerSockId).emit('booking:cancelled', cancelPayload);
      }
    }

    io.to(`ride:${booking.bookingId}`).emit('ride:cancelled', cancelPayload);
    io.to(`ride:${booking._id}`).emit('ride:cancelled', cancelPayload);
    io.to(`ride:${booking.bookingId}`).emit('booking:cancelled', cancelPayload);
    io.to(`ride:${booking._id}`).emit('booking:cancelled', cancelPayload);
  } catch (err) {
    console.error('Socket notification error on driver cancel:', err.message);
  }

  pushRide('customer', booking.customer, 'cancelled', booking.bookingId);
  emitBookingEvent('ride:cancelled', {
    bookingId: booking.bookingId,
    reason: cancellationText,
    details: details || '',
  });

  return sendSuccess(res, 200, 'Trip cancelled', { booking });
});

/**
 * @route   GET /api/driver/rides/history
 * @access  Private (Driver)
 */
const getRideHistory = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const rides = await Booking.find({
    driver: driverId,
    rideStatus: { $in: [
      ...activeStatuses, RIDE_STATUS.DRIVER_ASSIGNED, RIDE_STATUS.TRIP_COMPLETED,
      RIDE_STATUS.CANCELLED_BY_DRIVER, RIDE_STATUS.CANCELLED_BY_CUSTOMER, RIDE_STATUS.CANCELLED_BY_ADMIN,
    ] },
  }).select('-rideOtp').sort({ createdAt: -1 });
  return sendSuccess(res, 200, 'Ride history fetched', { rides });
});

/**
 * @route   GET /api/driver/rides/available
 * @access  Private (Driver)
 */
const getAvailableRides = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  if (await remainingRide(driverId)) {
    return sendSuccess(res, 200, 'Finish your active rides before accepting another.', {
      rides: [], blockedByActiveRide: true,
    });
  }
  const driver = await Driver.findById(driverId)
    .select('driverStatus onlineStatus availabilityStatus vehicle.type');
  if (!driver || driver.driverStatus !== DRIVER_STATUS.APPROVED ||
      driver.onlineStatus !== ONLINE_STATUS.ONLINE ||
      driver.availabilityStatus !== AVAILABILITY_STATUS.AVAILABLE) {
    return sendSuccess(res, 200, 'Go online to receive ride requests.', { rides: [] });
  }
  // Available rides only from the last 24 hours so drivers get fresh daily requests
  const twentyFourHoursAgo = new Date(Date.now() - 24 * 60 * 60 * 1000);
  const rides = await Booking.find({ 
    ...openOffer(driverId),
    bookingType: { $ne: 'tour_package' },
    createdAt: { $gte: twentyFourHoursAgo }
  })
    .select('-rideOtp -rejectedDrivers')
    .sort({ createdAt: -1 })
    .populate('customer', 'fullName profileImage rating');
  const eligible = rides.filter((ride) => ride.targetDriver ||
    normaliseVehicleType(ride.vehicleType) === normaliseVehicleType(driver.vehicle?.type));
  return sendSuccess(res, 200, 'Available rides fetched', { rides: eligible });
});

/**
 * @route   GET /api/driver/bookings/rides/:id
 * @access  Private (Driver)
 */
const getRideDetails = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { id } = req.params;
  const booking = await Booking.findOne({
    ...getBookingQuery(id),
    $or: [
      { driver: driverId },
      { ...openOffer(driverId), createdAt: { $gte: new Date(Date.now() - 86400000) } },
    ],
  })
    .select('-rideOtp -rejectedDrivers')
    .populate('customer', 'fullName phoneNumber rating profileImage')
    .populate('driver', 'fullName phoneNumber vehicle rating driverStatus')
    .populate('tourPackage', 'title days nights destinations imageUrl includes');

  if (!booking) throw ApiError.notFound('Ride booking not found');

  const DriverEarning = require('../models/DriverEarning.model');
  const earning = await DriverEarning.findOne({ booking: booking._id, driver: driverId });

  return sendSuccess(res, 200, 'Ride details retrieved', { 
    booking,
    earning: earning ? {
      driverEarnings: earning.driverEarnings,
      platformFee: earning.platformFee,
      fare: earning.fare,
      payoutStatus: earning.payoutStatus
    } : null
  });
});

/**
 * @route   GET /api/driver/rides/available-packages
 * @access  Private (Driver)
 */
const getUnassignedTourPackages = asyncHandler(async (req, res) => {
  if (await remainingRide(req.user._id)) {
    return sendSuccess(res, 200, 'Finish your active rides first.', { packages: [] });
  }
  const packages = await Booking.find({
    ...openOffer(req.user._id), bookingType: 'tour_package',
  }).select('-rideOtp -rejectedDrivers').sort({ createdAt: -1 })
    .populate('customer', 'fullName')
    .populate('tourPackage', 'title days nights destinations imageUrl includes');
    
  return sendSuccess(res, 200, 'Unassigned tour packages fetched', { packages });
});

/**
 * @route   GET /api/driver/dashboard
 * @access  Private (Driver)
 */
const getDashboardStats = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const today = new Date();
  today.setHours(0, 0, 0, 0);

  const [upcoming, todayTrips, completed, cancelled, driverInfo] = await Promise.all([
    Booking.countDocuments({ driver: driverId, rideStatus: { $in: [RIDE_STATUS.DRIVER_ACCEPTED, RIDE_STATUS.CONFIRMED, RIDE_STATUS.DRIVER_ARRIVING] } }),
    Booking.countDocuments({ driver: driverId, pickupDate: { $gte: today } }),
    Booking.countDocuments({ driver: driverId, rideStatus: RIDE_STATUS.TRIP_COMPLETED }),
    Booking.countDocuments({ driver: driverId, rideStatus: { $in: [RIDE_STATUS.CANCELLED_BY_DRIVER, RIDE_STATUS.CANCELLED_BY_CUSTOMER, RIDE_STATUS.CANCELLED_BY_ADMIN] } }),
    Driver.findById(driverId).select('onlineStatus availabilityStatus')
  ]);

  return sendSuccess(res, 200, 'Dashboard fetched', {
    stats: { upcoming, todayTrips, completed, cancelled },
    status: driverInfo
  });
});

module.exports = {
  toggleStatus,
  updateRideLocation,
  getCurrentRide,
  acceptRide,
  rejectRide,
  arriveRide,
  startRide,
  endRide,
  completeRide,
  cancelRide,
  getRideHistory,
  getAvailableRides,
  getRideDetails,
  getUnassignedTourPackages,
  getDashboardStats
};
