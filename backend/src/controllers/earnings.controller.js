// src/controllers/earnings.controller.js

const DriverEarning = require('../models/DriverEarning.model');
const Driver = require('../models/Driver.model');
const Booking = require('../models/Booking.model');
const Payout = require('../models/Payout.model');
const { sendSuccess } = require('../helpers/response.helper');
const ApiError = require('../utils/ApiError');
const asyncHandler = require('../utils/asyncHandler');
const { RIDE_STATUS } = require('../utils/constants');

/**
 * Helper to generate payout ID: PO-YYYYMMDD-XXXX
 */
const generatePayoutId = async () => {
  const dateObj = new Date();
  const year = dateObj.getFullYear();
  const month = String(dateObj.getMonth() + 1).padStart(2, '0');
  const day = String(dateObj.getDate()).padStart(2, '0');
  const datePrefix = `${year}${month}${day}`;

  const lastPayout = await Payout.findOne({
    payoutId: new RegExp(`^PO-${datePrefix}-`)
  }).sort({ createdAt: -1 });

  let nextSequence = 1;
  if (lastPayout && lastPayout.payoutId) {
    const parts = lastPayout.payoutId.split('-');
    if (parts.length === 3) {
      nextSequence = parseInt(parts[2], 10) + 1;
    }
  }

  return `PO-${datePrefix}-${String(nextSequence).padStart(4, '0')}`;
};

/**
 * @route   GET /api/v1/earnings/driver/dashboard
 * @access  Private (Driver)
 */
const getDriverEarningsDashboard = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const driver = await Driver.findById(driverId).select('walletBalance bankDetails fullName phoneNumber');

  // Use Indian calendar days even on a UTC server. Group older records into
  // one bucket so long histories never load every booking into Node.
  const dayMs = 86400000;
  const offset = 330 * 60000;
  const local = new Date(Date.now() + offset);
  local.setUTCHours(0, 0, 0, 0);
  const today = new Date(local.getTime() - offset);
  const startOfWeek = new Date(today.getTime() - local.getUTCDay() * dayMs);
  const startOfMonth = new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), 1) - offset);
  const graphStart = new Date(today.getTime() - 6 * dayMs);
  const dayBucket = date => ({ $cond: [
    { $gte: [date, graphStart] },
    { $dateToString: { date, format: '%Y-%m-%d', timezone: '+05:30' } },
    null,
  ] });
  const netSince = start => ({ $sum: { $cond: [
    { $gte: ['$createdAt', start] }, '$driverEarnings', 0,
  ] } });
  const [earnings, bookings, recentEarnings, pendingPayoutsAgg] = await Promise.all([
    DriverEarning.aggregate([
      { $match: { driver: driverId } },
      { $group: {
        _id: dayBucket('$createdAt'),
        gross: { $sum: '$fare' },
        net: { $sum: '$driverEarnings' },
        commission: { $sum: '$platformFee' },
        week: netSince(startOfWeek),
        month: netSince(startOfMonth),
      } },
    ]),
    Booking.aggregate([
      { $match: { driver: driverId, rideStatus: RIDE_STATUS.TRIP_COMPLETED } },
      { $project: {
        completed: { $ifNull: ['$completedAt', { $ifNull: ['$rideCompletedAt', '$updatedAt'] }] },
        km: { $cond: [{ $gt: ['$actualDistance', 0] }, '$actualDistance', '$estimatedDistance'] },
      } },
      { $group: { _id: dayBucket('$completed'), km: { $sum: '$km' }, count: { $sum: 1 } } },
    ]),
    DriverEarning.find({ driver: driverId })
      .sort({ createdAt: -1 })
      .limit(20)
      .populate('booking', 'bookingId pickupAddress dropAddress paymentMethod')
      .lean(),
    Payout.aggregate([
      { $match: { driver: driverId, status: { $in: ['Pending', 'Processing'] } } },
      { $group: { _id: null, sum: { $sum: '$amount' } } }
    ])
  ]);

  const sum = (rows, field) => rows.reduce((total, row) => total + row[field], 0);
  const distanceGraph = Array.from({ length: 7 }, (_, index) => {
    const day = new Date(local.getTime() - (6 - index) * dayMs);
    const date = day.toISOString().slice(0, 10);
    const rides = bookings.find(row => row._id === date);
    const income = earnings.find(row => row._id === date);
    return {
      day: ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][day.getUTCDay()],
      date,
      distanceKm: Math.round((rides?.km || 0) * 10) / 10,
      earnings: Math.round(income?.net || 0),
      ridesCount: rides?.count || 0,
    };
  });
  const current = distanceGraph[6];
  const todayGrossVal = earnings.find(row => row._id === current.date)?.gross || 0;
  return sendSuccess(res, 200, 'Driver Earnings Dashboard', {
    wallet: {
      balance: driver?.walletBalance || 0,
      pendingPayouts: pendingPayoutsAgg[0]?.sum || 0,
      bankDetails: driver?.bankDetails || {},
    },
    today: {
      earnings: current.earnings,
      grossFare: Math.round(todayGrossVal),
      ridesCount: current.ridesCount,
      distanceKm: current.distanceKm,
      hoursOnline: null, // No session duration is recorded.
    },
    lifetime: {
      totalEarnings: Math.round(sum(earnings, 'gross')),
      netEarnings: Math.round(sum(earnings, 'net')),
      commissionPaid: Math.round(sum(earnings, 'commission')),
      ridesCount: sum(bookings, 'count'),
      distanceKm: Math.round(sum(bookings, 'km') * 10) / 10,
    },
    thisWeek: Math.round(sum(earnings, 'week')),
    thisMonth: Math.round(sum(earnings, 'month')),
    distanceGraph,
    recentTransactions: recentEarnings.map((t) => ({
      id: t._id,
      rideId: t.booking?._id || t.booking,
      bookingId: t.booking?.bookingId || 'TRIP',
      amount: t.driverEarnings,
      fare: t.fare,
      commission: t.platformFee,
      paymentMethod: t.booking?.paymentMethod || 'Online',
      route: `${t.booking?.pickupAddress || 'Pickup'} → ${t.booking?.dropAddress || 'Drop'}`,
      date: t.createdAt,
    })),
  });
});

/**
 * @route   POST /api/v1/earnings/driver/payout-request
 * @access  Private (Driver)
 */
const requestPayout = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const { amount, payoutMethod, accountDetails } = req.body;

  const numAmount = Number(amount);
  if (!numAmount || numAmount < 100) {
    throw ApiError.badRequest('Minimum payout request amount is ₹100');
  }

  const driver = await Driver.findById(driverId);
  if (!driver) throw ApiError.notFound('Driver not found');

  if (driver.walletBalance < numAmount) {
    throw ApiError.badRequest(`Insufficient wallet balance. You have ₹${driver.walletBalance.toFixed(2)} available.`);
  }

  // Deduct from wallet balance atomically
  driver.walletBalance -= numAmount;
  if (accountDetails) {
    driver.bankDetails = { ...driver.bankDetails, ...accountDetails };
  }
  await driver.save();

  const payoutId = await generatePayoutId();
  const payout = new Payout({
    payoutId,
    driver: driverId,
    amount: numAmount,
    payoutMethod: payoutMethod || 'Bank Transfer',
    accountDetails: accountDetails || driver.bankDetails || {},
    status: 'Pending',
    requestedAt: new Date(),
  });

  await payout.save();

  return sendSuccess(res, 201, 'Payout request submitted successfully', {
    payout,
    remainingWalletBalance: driver.walletBalance,
  });
});

/**
 * @route   GET /api/v1/earnings/driver/payouts
 * @access  Private (Driver)
 */
const getDriverPayouts = asyncHandler(async (req, res) => {
  const driverId = req.user._id;
  const payouts = await Payout.find({ driver: driverId }).sort({ requestedAt: -1 });

  return sendSuccess(res, 200, 'Driver payouts fetched', { payouts });
});

/**
 * @route   GET /api/v1/earnings/driver/bank-details
 * @access  Private (Driver)
 */
const getDriverBankDetails = asyncHandler(async (req, res) => {
  const driver = await Driver.findById(req.user._id).select('bankDetails walletBalance');
  return sendSuccess(res, 200, 'Bank details fetched', {
    bankDetails: driver?.bankDetails || {},
    walletBalance: driver?.walletBalance || 0,
  });
});

/**
 * @route   PUT /api/v1/earnings/driver/bank-details
 * @access  Private (Driver)
 */
const updateDriverBankDetails = asyncHandler(async (req, res) => {
  const { accountHolderName, accountNumber, ifscCode, bankName, upiId } = req.body;
  const driver = await Driver.findById(req.user._id);

  driver.bankDetails = {
    accountHolderName: accountHolderName || driver.bankDetails?.accountHolderName,
    accountNumber: accountNumber || driver.bankDetails?.accountNumber,
    ifscCode: ifscCode || driver.bankDetails?.ifscCode,
    bankName: bankName || driver.bankDetails?.bankName,
    upiId: upiId || driver.bankDetails?.upiId,
  };

  await driver.save();

  return sendSuccess(res, 200, 'Bank details updated successfully', {
    bankDetails: driver.bankDetails,
  });
});

// ── Admin Payout & Earnings Controllers ────────────────────────────────────────

/**
 * @route   GET /api/v1/earnings/admin/payouts
 * @access  Private (Admin)
 */
const getAdminPayouts = asyncHandler(async (req, res) => {
  const { status, search, page = 1, limit = 20 } = req.query;

  const query = {};
  if (status && status !== 'All') {
    query.status = status;
  }

  const skip = (Number(page) - 1) * Number(limit);

  const [payouts, total] = await Promise.all([
    Payout.find(query)
      .sort({ requestedAt: -1 })
      .skip(skip)
      .limit(Number(limit))
      .populate('driver', 'fullName phoneNumber profileImage email walletBalance'),
    Payout.countDocuments(query),
  ]);

  return sendSuccess(res, 200, 'All payout requests', {
    payouts,
    total,
    page: Number(page),
    totalPages: Math.ceil(total / Number(limit)),
  });
});

/**
 * @route   PATCH /api/v1/earnings/admin/payouts/:id/status
 * @access  Private (Admin)
 */
const updatePayoutStatus = asyncHandler(async (req, res) => {
  const { id } = req.params;
  const { status, transactionReference, adminNotes, rejectionReason } = req.body;

  const payout = await Payout.findById(id).populate('driver');
  if (!payout) throw ApiError.notFound('Payout request not found');

  const previousStatus = payout.status;
  payout.status = status;

  if (transactionReference) payout.transactionReference = transactionReference;
  if (adminNotes) payout.adminNotes = adminNotes;
  if (rejectionReason) payout.rejectionReason = rejectionReason;

  if (status === 'Paid') {
    payout.processedAt = new Date();
    payout.processedBy = req.user._id;
  } else if (status === 'Rejected' && previousStatus !== 'Rejected') {
    // Refund the amount back to driver wallet
    await Driver.findByIdAndUpdate(payout.driver._id, {
      $inc: { walletBalance: payout.amount }
    });
    payout.processedAt = new Date();
    payout.processedBy = req.user._id;
  }

  await payout.save();

  return sendSuccess(res, 200, `Payout marked as ${status}`, { payout });
});

/**
 * @route   GET /api/v1/earnings/admin/dashboard
 * @access  Private (Admin)
 */
const getAdminEarningsDashboard = asyncHandler(async (req, res) => {
  const [totalPlatformFee, totalDriverPayout, pendingPayouts] = await Promise.all([
    DriverEarning.aggregate([{ $group: { _id: null, sum: { $sum: '$platformFee' } } }]),
    DriverEarning.aggregate([{ $group: { _id: null, sum: { $sum: '$driverEarnings' } } }]),
    Payout.aggregate([
      { $match: { status: 'Pending' } },
      { $group: { _id: null, sum: { $sum: '$amount' }, count: { $sum: 1 } } }
    ])
  ]);

  return sendSuccess(res, 200, 'Admin Earnings Dashboard', {
    totalPlatformRevenue: totalPlatformFee[0] ? totalPlatformFee[0].sum : 0,
    totalDriverPayouts: totalDriverPayout[0] ? totalDriverPayout[0].sum : 0,
    pendingPayouts: {
      amount: pendingPayouts[0]?.sum || 0,
      count: pendingPayouts[0]?.count || 0,
    }
  });
});

module.exports = {
  getDriverEarningsDashboard,
  requestPayout,
  getDriverPayouts,
  getDriverBankDetails,
  updateDriverBankDetails,
  getAdminPayouts,
  updatePayoutStatus,
  getAdminEarningsDashboard,
};
