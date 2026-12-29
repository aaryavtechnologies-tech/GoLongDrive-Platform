// src/config/socket.js
// Socket.io — handles driver & customer real-time connections.

const { Server } = require('socket.io');
let nearbyRefreshPending = false;
const logger = require('../utils/logger');
const { verifyAccessToken } = require('../services/auth.service');
const { ROLES } = require('../utils/constants');
const Booking = require('../models/Booking.model');


let io = null;
// Maps driverId (string) → socket.id
const driverSockets = new Map();
// Maps customerId (string) → socket.id
const customerSockets = new Map();

/**
 * Attaches Socket.io to the existing HTTP server.
 * @param {import('http').Server} httpServer
 * @returns {import('socket.io').Server}
 */
const initSocket = (httpServer) => {
  io = new Server(httpServer, {
    cors: {
      origin: '*', // mobile apps don't have a fixed origin
      methods: ['GET', 'POST'],
      credentials: true,
    },
    // Ping every 25 s, disconnect after 60 s of inactivity
    pingTimeout: 60000,
    pingInterval: 25000,
  });

  io.use((socket, next) => {
    const header = socket.handshake.headers.authorization || '';
    try {
      const { id, role } = verifyAccessToken(header.replace(/^Bearer /i, ''));
      if (!id || !Object.values(ROLES).includes(role)) return next(new Error('Invalid account'));
      socket.data.account = { id: String(id), role };
      next();
    } catch {
      next(new Error('Authentication required'));
    }
  });

  io.on('connection', (socket) => {
    const { id, role } = socket.data.account;
    if (role === ROLES.CUSTOMER) socket.join('customer:nearby');
    if (role === ROLES.ADMIN) socket.join('admin:bookings');
    logger.info(`🔌  Socket connected: ${socket.id}`);

    // ── Driver registers ─────────────────────────────────────────────────────
    socket.on('driver:join', ({ driverId } = {}) => {
      if (role === ROLES.DRIVER && driverId === id) {
        driverSockets.set(driverId.toString(), socket.id);
        logger.info(`✅  Driver ${driverId} joined — socket: ${socket.id} | Total drivers online: ${driverSockets.size}`);
      }
    });

    // ── Customer registers ───────────────────────────────────────────────────
    socket.on('customer:join', ({ customerId } = {}) => {
      if (role === ROLES.CUSTOMER && customerId === id) {
        customerSockets.set(customerId.toString(), socket.id);
        logger.info(`✅  Customer ${customerId} joined — socket: ${socket.id}`);
      }
    });

    // ── Ride Room Join ───────────────────────────────────────────────────────
    socket.on('ride:join', async ({ bookingId } = {}) => {
      if (typeof bookingId !== 'string' || !bookingId || role === ROLES.ADMIN) return;
      const key = /^[a-f0-9]{24}$/i.test(bookingId) ? '_id' : 'bookingId';
      const owner = role === ROLES.DRIVER ? 'driver' : 'customer';
      try {
        const ride = await Booking.exists({ [key]: bookingId, [owner]: id });
        if (ride && socket.connected) socket.join(`ride:${bookingId}`);
      } catch (error) {
        logger.warn('Could not verify ride membership');
      }
    });

    // ── Driver idle/online GPS location update ───────────────────────────────
    socket.on('driver:update_location', async (data) => {
      const { driverId, latitude, longitude, heading } = data || {};
      if (role !== ROLES.DRIVER || driverId !== id || latitude == null || longitude == null) return;
      try {
        const Driver = require('../models/Driver.model');
        await Driver.findByIdAndUpdate(driverId, {
          currentLocation: {
            lat: Number(latitude),
            lng: Number(longitude),
            heading: Number(heading) || 0,
            updatedAt: new Date(),
          },
        });
        notifyNearbyChanged();
      } catch (err) {
        logger.warn(`driver:update_location DB error: ${err.message}`);
      }
    });

    // ── Real-time Driver GPS Broadcast ───────────────────────────────────────
    socket.on('driver:location_update', async (data) => {
      if (role !== ROLES.DRIVER) return;
      const { bookingId, latitude, longitude, heading, speed } = data || {};
      if (typeof bookingId !== 'string' || !bookingId) return;
      const key = /^[a-f0-9]{24}$/i.test(bookingId) ? '_id' : 'bookingId';
      const driverId = id;
      const ride = await Booking.findOne({ [key]: bookingId, driver: driverId })
        .select('customer').lean().catch(() => null);
      if (!ride) return;
      const customerId = ride.customer;
      const payload = {
        bookingId,
        driverId,
        latitude,
        longitude,
        heading: heading || 0,
        speed: speed || 0,
        timestamp: Date.now(),
      };

      if (driverId && latitude != null && longitude != null) {
        const Driver = require('../models/Driver.model');
        Driver.findByIdAndUpdate(driverId, {
          currentLocation: {
            lat: Number(latitude),
            lng: Number(longitude),
            heading: Number(heading) || 0,
            updatedAt: new Date(),
          },
        }).then(notifyNearbyChanged).catch(() => {});
      }

      if (customerId) {
        const custSockId = customerSockets.get(customerId.toString());
        if (custSockId) {
          io.to(custSockId).emit('driver:location', payload);
        }
      }
      if (bookingId) {
        socket.to(`ride:${bookingId}`).emit('driver:location', payload);
      }
    });

    // ── Cleanup on disconnect ────────────────────────────────────────────────
    socket.on('disconnect', (reason) => {
      // Remove driver if disconnected
      for (const [driverId, sockId] of driverSockets.entries()) {
        if (sockId === socket.id) {
          driverSockets.delete(driverId);
          logger.info(`❌  Driver ${driverId} disconnected — reason: ${reason}`);
          break;
        }
      }
      // Remove customer if disconnected
      for (const [customerId, sockId] of customerSockets.entries()) {
        if (sockId === socket.id) {
          customerSockets.delete(customerId);
          logger.info(`❌  Customer ${customerId} disconnected — reason: ${reason}`);
          break;
        }
      }
      logger.info(`❌  Socket disconnected: ${socket.id} — reason: ${reason}`);
    });
  });

  logger.info('✅  Socket.io initialised');
  return io;
};

/**
 * Returns the active Socket.io instance.
 * Throws if called before initSocket().
 */
const getIO = () => {
  if (!io) throw new Error('Socket.io not initialised. Call initSocket() first.');
  return io;
};

const notifyNearbyChanged = () => {
  if (!io || nearbyRefreshPending) return;
  nearbyRefreshPending = true;
  setTimeout(() => {
    nearbyRefreshPending = false;
    io.to('customer:nearby').emit('nearby:changed');
  }, 800);
};

/**
 * Get the socket ID for a specific driver
 * @param {string|ObjectId} driverId
 * @returns {string|undefined}
 */
const getDriverSocket = (driverId) => {
  return driverSockets.get(driverId.toString());
};

/**
 * Get the socket ID for a specific customer
 * @param {string|ObjectId} customerId
 * @returns {string|undefined}
 */
const getCustomerSocket = (customerId) => {
  return customerSockets.get(customerId.toString());
};

/**
 * Emit a city:request event to a specific driver socket.
 * Used ONLY for local/city ride bookings — separate from ride:request (long-distance).
 * @param {string} driverSocketId
 * @param {Object} booking
 */
const emitCityRideRequest = (driverSocketId, booking) => {
  try {
    const ioInstance = getIO();
    ioInstance.to(driverSocketId).emit('city:request', { booking });
    logger.info(`📤  [City] city:request → socket ${driverSocketId} | booking: ${booking.bookingId || booking._id}`);
  } catch (error) {
    logger.error(`❌  emitCityRideRequest error: ${error.message}`);
  }
};

module.exports = { initSocket, getIO, getDriverSocket, getCustomerSocket, emitCityRideRequest, notifyNearbyChanged };
