const { pushRide } = require('./push.service');
// src/services/booking.service.js

const Booking = require('../models/Booking.model');
const BookingTimeline = require('../models/BookingTimeline.model');
const { getIO, getDriverSocket, getCustomerSocket, emitCityRideRequest } = require('../config/socket');
const logger = require('../utils/logger');

const assignmentTimers = new Map();
const OFFER_WINDOW_MS = 10 * 60 * 1000;


// ── Vehicle Type Normalisation ────────────────────────────────────────────────
// Normalise vehicle type strings so "Toyota Innova", "Innova Crysta", "innova"
// all map to the same canonical key. This fixes the silent zero-driver query bug.
const VEHICLE_TYPE_MAP = {
  // Auto / Rickshaw variants
  auto: 'Auto',
  'auto rickshaw': 'Auto',
  autorickshaw: 'Auto',
  rickshaw: 'Auto',
  'three wheeler': 'Auto',
  // Sedan / Car variants
  car: 'Sedan',
  sedan: 'Sedan',
  'city sedan': 'Sedan',
  swift: 'Sedan',
  dzire: 'Sedan',
  'honda city': 'Sedan',
  hyundai: 'Sedan',
  verna: 'Sedan',
  // SUV variants
  suv: 'SUV',
  'city xl': 'SUV',
  creta: 'SUV',
  brezza: 'SUV',
  'scorpio n': 'SUV',
  scorpio: 'SUV',
  'thar': 'SUV',
  // Innova variants
  innova: 'Innova',
  'innova crysta': 'Innova',
  'toyota innova': 'Innova',
  crysta: 'Innova',
  // Tempo/Traveller
  tempo: 'Tempo Traveller',
  traveller: 'Tempo Traveller',
  'tempo traveller': 'Tempo Traveller',
  // Luxury
  luxury: 'Luxury',
  bmw: 'Luxury',
  mercedes: 'Luxury',
  audi: 'Luxury',
  // Hatchback / Mini variants
  hatchback: 'Hatchback',
  mini: 'Hatchback',
  'city mini': 'Hatchback',
  wagonr: 'Hatchback',
  'wagon r': 'Hatchback',
  alto: 'Hatchback',
  // Misc typos and complex strings
  invoa: 'Innova',
  'sedan (dzire, etios or similar)': 'Sedan',
};

/**
 * Normalise a raw vehicle type string from either booking or driver profile
 * to a canonical category that can be compared.
 * E.g., "Toyota Innova Crysta" → "Innova"
 * @param {string} raw
 * @returns {string}
 */
const normaliseVehicleType = (raw) => {
  if (!raw) return '';
  const lower = raw.trim().toLowerCase();

  // Exact match first
  if (VEHICLE_TYPE_MAP[lower]) return VEHICLE_TYPE_MAP[lower];

  // Partial / keyword match
  for (const [key, canonical] of Object.entries(VEHICLE_TYPE_MAP)) {
    if (lower.includes(key)) return canonical;
  }

  // Capitalise original as fallback — at least ensure consistent casing
  return raw.trim().charAt(0).toUpperCase() + raw.trim().slice(1);
};

// ─────────────────────────────────────────────────────────────────────────────

/**
 * Generate an auto-increment booking ID: CAB-YYYYMMDD-XXXX
 */
const generateBookingId = async () => {
  const dateObj = new Date();
  const year = dateObj.getFullYear();
  const month = String(dateObj.getMonth() + 1).padStart(2, '0');
  const day = String(dateObj.getDate()).padStart(2, '0');
  const datePrefix = `${year}${month}${day}`; // YYYYMMDD
  
  // Find the last booking for today to increment the count
  const lastBooking = await Booking.findOne({
    bookingId: new RegExp(`^CAB-${datePrefix}-`)
  }).sort({ createdAt: -1 });

  let nextSequence = 1;
  if (lastBooking && lastBooking.bookingId) {
    const parts = lastBooking.bookingId.split('-');
    if (parts.length === 3) {
      nextSequence = parseInt(parts[2], 10) + 1;
    }
  }

  const sequenceStr = String(nextSequence).padStart(4, '0');
  return `CAB-${datePrefix}-${sequenceStr}`;
};

/**
 * Add an entry to the booking timeline
 * @param {string|ObjectId} bookingId - The MongoDB ObjectId of the booking
 * @param {string} action - Action performed (e.g., 'Booking Created')
 * @param {string} performedBy - User ID or 'Admin'/'System'
 * @param {string} remarks - Additional notes
 */
const addTimelineEntry = async (bookingId, action, performedBy, remarks = '') => {
  try {
    await BookingTimeline.create({
      booking: bookingId,
      action,
      performedBy,
      remarks
    });
  } catch (error) {
    console.error('Failed to create timeline entry:', error);
  }
};

/**
 * Emit a booking event via Socket.io to a SPECIFIC socket (targeted).
 * Booking updates go to their participants and authenticated administrators.
 * @param {string} event - Event name
 * @param {Object} data - Payload to send
 * @param {string} [socketId] - Target socket ID (optional — omit to broadcast)
 */
const emitBookingEvent = (event, data, socketId = null) => {
  try {
    const io = getIO();
    if (socketId) {
      io.to(socketId).emit(event, data);
    } else {
      let audience = io.to('admin:bookings');
      if (data.bookingId) audience = audience.to(`ride:${data.bookingId}`);
      if (data._id) audience = audience.to(`ride:${data._id}`);
      audience.emit(event, data);
    }
  } catch (error) {
    console.error('Socket.io error:', error.message);
  }
};

/**
 * Notify a specific customer that a driver has been assigned to their booking.
 * Emits booking:driver_assigned with full driver + booking details.
 * @param {ObjectId} customerId
 * @param {Object} booking - The populated booking document
 * @param {Object} driver - The driver document
 */
const notifyCustomerDriverAssigned = async (customerId, booking, driver) => {
  try {
    const customerSocketId = getCustomerSocket(customerId._id ? customerId._id : customerId);
    const payload = {
      bookingId: booking.bookingId,
      _id: booking._id,
      rideStatus: booking.rideStatus,
      rideOtp: booking.rideOtp || '',
      isShortRide: !!booking.isShortRide,
      driver: {
        id: driver._id,
        fullName: driver.fullName,
        phoneNumber: driver.phoneNumber,
        profileImage: driver.profileImage,
        vehicle: driver.vehicle,
        rating: driver.rating || null,
        currentLocation: driver.currentLocation || null,
      },
    };
    const io = getIO();
    if (customerSocketId) {
      io.to(customerSocketId).emit('booking:driver_assigned', payload);
      if (booking.isShortRide || booking.bookingType === 'local' || booking.bookingType === 'city_ride') {
        io.to(customerSocketId).emit('city:driver_assigned', payload);
      }
      console.log(`📲  Notified customer ${customerId} — driver assigned: ${driver.fullName}`);
    } else {
      console.log(`⚠️  Customer ${customerId} not connected via socket — they will poll`);
    }
    io.to(`ride:${booking.bookingId}`).emit('booking:driver_assigned', payload);
    io.to(`ride:${booking._id}`).emit('booking:driver_assigned', payload);
  } catch (error) {
    console.error('Customer notify error:', error);
  }
};

/**
 * Notify all OTHER drivers who received the broadcast that the ride is taken.
 * They show "Missed — Another driver accepted" on their screen.
 * @param {Array} driverIds - All driver IDs who were sent the original broadcast
 * @param {string} winnerDriverId - The driver who accepted
 * @param {string} bookingIdStr - The booking's bookingId string
 */
const notifyOtherDriversRideTaken = (driverIds, winnerDriverId, bookingIdStr) => {
  const others = driverIds.filter(id => id.toString() !== winnerDriverId.toString());
  if (others.length) pushRide('driver', others, 'taken', bookingIdStr);
  try {
    const io = getIO();
    driverIds.forEach((dId) => {
      if (dId.toString() === winnerDriverId.toString()) return;
      const sockId = getDriverSocket(dId);
      if (sockId) {
        io.to(sockId).emit('ride:request_taken', { bookingId: bookingIdStr });
      }
    });
  } catch (error) {
    console.error('notifyOtherDriversRideTaken error:', error);
  }
};

const notifyOfferedDriversRideCancelled = (booking) => {
  const ids = [...new Set([
    ...(booking.offeredDrivers || []), booking.targetDriver, booking.driver,
  ].filter(Boolean).map(id => (id._id || id).toString()))];
  if (!ids.length) return;
  pushRide('driver', ids, 'cancelled', booking.bookingId);
  try {
    const io = getIO();
    const payload = { bookingId: booking.bookingId, _id: booking._id,
      status: booking.rideStatus };
    for (const id of ids) {
      const socketId = getDriverSocket(id);
      if (socketId) io.to(socketId).emit('ride:cancelled', payload);
    }
  } catch (error) {
    console.error('notifyOfferedDriversRideCancelled error:', error);
  }
  global._broadcastMap?.delete(booking._id.toString());
};

/**
 * Handle Driver Rejection / Timeout
 * @param {string} bookingId
 * @param {string} driverId
 * @param {string} reason
 */
const handleDriverRejection = async (bookingId, driverId, reason) => {
  try {
    const Driver = require('../models/Driver.model');
    const { RIDE_STATUS, AVAILABILITY_STATUS } = require('../utils/constants');
    const isObjectId = /^[a-fA-F0-9]{24}$/.test(bookingId);
    const b = await Booking.findOne(isObjectId ? { _id: bookingId } : { bookingId });
    if (!b) return;

    // Record rejection to avoid re-showing to this driver
    await Booking.findByIdAndUpdate(b._id, {
      $addToSet: { rejectedDrivers: driverId },
    });

    const isTargeted = b.targetDriver && b.targetDriver.toString() === driverId.toString();

    // Case 1: Driver rejected a broadcast / targeted SEARCHING_DRIVER request
    if (b.rideStatus === RIDE_STATUS.SEARCHING_DRIVER) {
      await addTimelineEntry(b._id, 'Driver Rejected Request', driverId, reason);

      if (isTargeted) {
        b.targetDriver = null;
        await b.save();

        // Notify customer immediately so they can pick another driver or broadcast
        try {
          const io = getIO();
          const custSock = b.customer ? getCustomerSocket(b.customer) : null;
          const rejPayload = {
            bookingId: b.bookingId,
            _id: b._id,
            driverId: driverId.toString(),
            reason: reason || 'Driver is unavailable right now',
          };
          if (custSock) {
            io.to(custSock).emit('city:driver_rejected', rejPayload);
          }
          io.to(`ride:${b.bookingId}`).emit('city:driver_rejected', rejPayload);
          io.to(`ride:${b._id}`).emit('city:driver_rejected', rejPayload);
        } catch (err) {
          console.error('city:driver_rejected emit error:', err.message);
        }
      }
      return;
    }

    // Case 2: Driver rejected an assigned ride
    if (b.rideStatus !== RIDE_STATUS.DRIVER_ASSIGNED) return;
    if (b.driver && b.driver.toString() !== driverId.toString()) return;

    // Unassign driver
    b.driver = null;
    b.targetDriver = null;
    b.rideStatus = RIDE_STATUS.SEARCHING_DRIVER;
    await b.save();

    await addTimelineEntry(b._id, 'Driver Rejected', driverId, reason);
    emitBookingEvent('driver:rejected', { bookingId: b.bookingId, reason });

    // Free the driver
    await Driver.findByIdAndUpdate(driverId, { availabilityStatus: AVAILABILITY_STATUS.AVAILABLE });
    require('../config/socket').notifyNearbyChanged();

    // Try finding another driver via broadcast first
    await broadcastRideRequest(b._id);
  } catch (error) {
    console.error('Rejection handler error:', error);
  }
};

/**
 * Broadcast ride request to all online eligible drivers
 * @param {string|ObjectId} bookingId
 */
const broadcastRideRequest = async (bookingId) => {
  try {
    const { RIDE_STATUS, AVAILABILITY_STATUS, DRIVER_STATUS, ONLINE_STATUS } = require('../utils/constants');
    const Driver = require('../models/Driver.model');

    const booking = await Booking.findById(bookingId).populate('customer', 'fullName phoneNumber profileImage');
    if (!booking) return;

    if (![RIDE_STATUS.PENDING, RIDE_STATUS.SEARCHING_DRIVER].includes(booking.rideStatus)) {
      return;
    }

    booking.rideStatus = RIDE_STATUS.SEARCHING_DRIVER;
    clearAssignmentTimer(booking._id);
    await booking.save();

    // Normalise vehicle type from booking to compare fairly
    const normalised = normaliseVehicleType(booking.vehicleType);

    // Determine if this is a city/local ride — emit city:request, otherwise ride:request
    const bookingTypeLower = (booking.bookingType || '').toLowerCase();
    const tripTypeLower   = (booking.tripType   || '').toLowerCase();
    const isCityRide = bookingTypeLower === 'local' || bookingTypeLower === 'city' || bookingTypeLower === 'city_ride' ||
                       tripTypeLower    === 'local' || tripTypeLower    === 'city' || tripTypeLower === 'city ride' ||
                       booking.isShortRide;

    const rejectedSet = new Set((booking.rejectedDrivers || []).map((id) => id.toString()));

    let availableDrivers = [];

    if (booking.targetDriver) {
      const targeted = await Driver.findOne({
        _id: booking.targetDriver,
        driverStatus: DRIVER_STATUS.APPROVED,
        onlineStatus: ONLINE_STATUS.ONLINE,
        availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
      });
      if (targeted && !rejectedSet.has(targeted._id.toString())) {
        availableDrivers = [targeted];
      }
    } else {
      // Fetch all approved + online + available drivers
      const query = {
        driverStatus: DRIVER_STATUS.APPROVED,
        onlineStatus: ONLINE_STATUS.ONLINE,
        availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
      };

      const allOnlineDrivers = await Driver.find(query);

      // Filter by normalised vehicle type (flexible matching) & exclude drivers who already rejected
      availableDrivers = allOnlineDrivers.filter((d) => {
        if (rejectedSet.has(d._id.toString())) return false;
        const dType = normaliseVehicleType(d.vehicle?.type);
        return dType.toLowerCase() === normalised.toLowerCase();
      });
    }

    booking.offerExpiresAt = new Date(Date.now() + OFFER_WINDOW_MS);
    booking.offeredDrivers = availableDrivers.map((driver) => driver._id);
    await booking.save();

    if (availableDrivers.length === 0) {
      await addTimelineEntry(booking._id, 'Broadcast Pending', 'System',
        `No online drivers found for vehicle type "${booking.vehicleType}" (normalised: "${normalised}").`);
    } else {
      await addTimelineEntry(booking._id, 'Ride Broadcasted', 'System',
        `Sent ride request to ${availableDrivers.length} online driver(s) for type "${normalised}"`);
      
      const fare = Number(booking.finalFare ?? booking.estimatedFare);
      const distance = Number(booking.estimatedDistance);
      const pickup = String(booking.pickupAddress || 'Pickup').split(',')[0].slice(0, 32);
      const drop = String(booking.dropAddress || 'Drop-off').split(',')[0].slice(0, 32);
      const title = Number.isFinite(fare) && fare > 0
        ? `New ride request · ₹${Math.round(fare)}` : 'New ride request';
      const trip = Number.isFinite(distance) && distance > 0
        ? `${distance.toFixed(1)} km · ` : '';
      pushRide('driver', availableDrivers.map(d => d._id), 'offer', booking.bookingId,
        [title, `${trip}${pickup} → ${drop}. Tap to accept.`]);
      const io = getIO();
      // Store which drivers received this broadcast so we can notify them when taken
      const broadcastedDriverIds = availableDrivers.map(driver => driver._id);
      const eventName = isCityRide ? 'city:request' : 'ride:request';

      availableDrivers.forEach((driver) => {
        const socketId = getDriverSocket(driver._id);
        if (socketId) {
          if (isCityRide) {
            emitCityRideRequest(socketId, booking);
          } else {
            io.to(socketId).emit('ride:request', { booking });
          }
          logger.info(`📤  [${isCityRide ? 'City' : 'LongDist'}] ${eventName} → driver: ${driver.fullName} (${driver._id}) | booking: ${booking.bookingId}`);
        } else {
          logger.warn(`⚠️  Driver ${driver.fullName} (${driver._id}) is online but has no active socket`);
        }
      });

      // Store broadcasted driver IDs in memory for this booking (for race-condition cleanup)
      if (!global._broadcastMap) global._broadcastMap = new Map();
      global._broadcastMap.set(booking._id.toString(), broadcastedDriverIds);
    }

    // Ten-minute offer window. The final accept check uses offerExpiresAt.
    //  • For city rides: notify customer no driver accepted so they can pick another driver
    //  • For long-distance rides: fall back to random assignment as before
    const timer = setTimeout(async () => {
      assignmentTimers.delete(booking._id.toString());
      const b = await Booking.findById(booking._id);
      if (b && b.rideStatus === RIDE_STATUS.SEARCHING_DRIVER) {
        if (isCityRide) {
          await addTimelineEntry(b._id, 'City Ride Timeout', 'System', 'No driver accepted within 10 minutes.');
          if (b.customer) {
            pushRide('customer', b.customer, 'unavailable', b.bookingId);
            const custSocketId = getCustomerSocket(b.customer);
            if (custSocketId) {
              const io = getIO();
              io.to(custSocketId).emit('booking:no_driver', {
                bookingId: b.bookingId,
                _id: b._id,
                message: 'Driver did not respond in time. Please select another driver or retry.',
              });
            }
          }
        } else {
          await addTimelineEntry(b._id, 'Broadcast Timeout', 'System', 'No driver accepted in 10 minutes (or none available). Falling back to random assignment.');
          randomFallbackAssign(b._id);
        }
      }
    }, OFFER_WINDOW_MS);

    assignmentTimers.set(booking._id.toString(), timer);

  } catch (error) {
    console.error('Broadcast error:', error);
  }
};

/**
 * Fallback: assign a random eligible driver (even offline), checking date conflicts.
 * FIXED: now emits ride:request to the specific assigned driver's socket.
 * FIXED: now notifies the customer via socket.
 * @param {string|ObjectId} bookingId
 */
const randomFallbackAssign = async (bookingId) => {
  try {
    const { RIDE_STATUS, AVAILABILITY_STATUS, DRIVER_STATUS, ONLINE_STATUS } = require('../utils/constants');
    const Driver = require('../models/Driver.model');

    let booking = await Booking.findById(bookingId).populate('customer', 'fullName phoneNumber profileImage');
    if (!booking || booking.rideStatus !== RIDE_STATUS.SEARCHING_DRIVER) return;

    const startOfDay = new Date(booking.pickupDate);
    startOfDay.setHours(0, 0, 0, 0);
    const endOfDay = new Date(booking.pickupDate);
    endOfDay.setHours(23, 59, 59, 999);

    const conflictingBookings = await Booking.find({
      pickupDate: { $gte: startOfDay, $lte: endOfDay },
      rideStatus: { $nin: [RIDE_STATUS.CANCELLED_BY_CUSTOMER, RIDE_STATUS.CANCELLED_BY_DRIVER, RIDE_STATUS.CANCELLED_BY_ADMIN] },
      driver: { $ne: null }
    }).select('driver');

    const busyDriverIds = conflictingBookings.map((b) => b.driver);

    // Normalise vehicle type for flexible matching
    const normalised = normaliseVehicleType(booking.vehicleType);

    const allApprovedDrivers = await Driver.find({
      _id: { $nin: busyDriverIds },
      availabilityStatus: AVAILABILITY_STATUS.AVAILABLE,
      driverStatus: DRIVER_STATUS.APPROVED,
    });

    // Filter by vehicle type
    const eligibleDrivers = allApprovedDrivers.filter((d) => {
      const dType = normaliseVehicleType(d.vehicle?.type);
      return dType.toLowerCase() === normalised.toLowerCase();
    });

    if (eligibleDrivers.length === 0) {
      await addTimelineEntry(booking._id, 'Fallback Assign Failed', 'System',
        `No eligible drivers (even offline) found for vehicle type "${normalised}" on this date.`);
      // Notify customer that no driver is available right now
      if (booking.customer) {
        pushRide('customer', booking.customer, 'unavailable', booking.bookingId);
        const custSocketId = getCustomerSocket(booking.customer);
        if (custSocketId) {
          const io = getIO();
          io.to(custSocketId).emit('booking:no_driver', {
            bookingId: booking.bookingId,
            message: 'No drivers available right now. Our team will assign one shortly.',
          });
        }
      }
      return;
    }

    const randomIndex = Math.floor(Math.random() * eligibleDrivers.length);
    const selectedDriver = eligibleDrivers[randomIndex];

    // A driver may have accepted while we were looking for candidates.
    booking = await Booking.findOneAndUpdate(
      { _id: bookingId, rideStatus: RIDE_STATUS.SEARCHING_DRIVER },
      { $set: { driver: selectedDriver._id, rideStatus: RIDE_STATUS.DRIVER_ASSIGNED, assignedAt: new Date() } },
      { new: true }
    ).populate('customer', 'fullName phoneNumber profileImage');
    if (!booking) return;

    pushRide('driver', selectedDriver._id, 'assigned', booking.bookingId);
    pushRide('customer', booking.customer, 'assigned', booking.bookingId);
    // If the driver is online, mark as busy
    if (selectedDriver.onlineStatus === ONLINE_STATUS.ONLINE) {
      selectedDriver.availabilityStatus = AVAILABILITY_STATUS.BUSY;
      require('../config/socket').notifyNearbyChanged();
      await selectedDriver.save();

      // Emit ride:request or city:request to the specific assigned driver's socket
      const driverSocketId = getDriverSocket(selectedDriver._id);
      if (driverSocketId) {
        const bookingTypeLower = (booking.bookingType || '').toLowerCase();
        const tripTypeLower   = (booking.tripType   || '').toLowerCase();
        const isCityRide = bookingTypeLower === 'local' || bookingTypeLower === 'city' ||
                           tripTypeLower    === 'local' || tripTypeLower    === 'city' ||
                           booking.isShortRide;
        if (isCityRide) {
          emitCityRideRequest(driverSocketId, booking);
        } else {
          const io = getIO();
          io.to(driverSocketId).emit('ride:request', { booking });
        }
        logger.info(`📤  [Fallback] ${isCityRide ? 'city:request' : 'ride:request'} → driver: ${selectedDriver.fullName} | booking: ${booking.bookingId}`);
      }
    }

    await addTimelineEntry(booking._id, 'Driver Assigned', 'System',
      `Fallback random assigned to driver ${selectedDriver.fullName} (${selectedDriver._id})`);

    // ── Notify customer in real time (NEW) ──────────────────────────────────
    if (booking.customer) {
      const customerId = booking.customer._id ? booking.customer._id : booking.customer;
      await notifyCustomerDriverAssigned(customerId, booking, selectedDriver);
    }

    // Legacy admin-panel broadcast (no customer/driver targeting)
    emitBookingEvent('driver:assigned', { bookingId: booking.bookingId, driverId: selectedDriver._id });

  } catch (error) {
    console.error('Random Assign error:', error);
  }
};

const clearAssignmentTimer = (bookingId) => {
  const timer = assignmentTimers.get(bookingId.toString());
  if (timer) {
    clearTimeout(timer);
    assignmentTimers.delete(bookingId.toString());
  }
};

module.exports = {
  generateBookingId,
  addTimelineEntry,
  emitBookingEvent,
  broadcastRideRequest,
  randomFallbackAssign,
  clearAssignmentTimer,
  handleDriverRejection,
  notifyCustomerDriverAssigned,
  notifyOtherDriversRideTaken,
  notifyOfferedDriversRideCancelled,
  normaliseVehicleType,
};
