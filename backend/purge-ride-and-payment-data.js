require('dotenv').config();
const mongoose = require('mongoose');

const Booking = require('./src/models/Booking.model');
const BookingTimeline = require('./src/models/BookingTimeline.model');
const DriverEarning = require('./src/models/DriverEarning.model');
const Invoice = require('./src/models/Invoice.model');
const Payment = require('./src/models/Payment.model');
const Payout = require('./src/models/Payout.model');
const Review = require('./src/models/Review.model');
const SupportTicket = require('./src/models/SupportTicket.model');
const Customer = require('./src/models/Customer.model');
const Driver = require('./src/models/Driver.model');
const TourPackage = require('./src/models/TourPackage.model');
const VehicleType = require('./src/models/VehicleType.model');

const rideBookingFilter = {
  bookingType: { $ne: 'tour_package' },
  tourPackage: null,
};

const execute = process.argv.includes('--execute');
const confirmed =
  process.argv.includes('--confirm-production-delete-all-ride-and-payment-data');
const expectedDbArg = process.argv.find((arg) =>
  arg.startsWith('--confirm-db='),
);
const expectedDbName = expectedDbArg?.slice('--confirm-db='.length);

async function getDeleteSpecs(session) {
  const bookingQuery = Booking.find(rideBookingFilter).distinct('_id');
  if (session) bookingQuery.session(session);
  const rideBookingIds = await bookingQuery;

  return [
    ['Ride bookings (tour-package bookings are preserved)', Booking, rideBookingFilter],
    ['Ride booking timelines', BookingTimeline, { booking: { $in: rideBookingIds } }],
    ['Ride payment transactions and refunds', Payment, { booking: { $in: rideBookingIds } }],
    ['Ride driver earning ledgers', DriverEarning, { booking: { $in: rideBookingIds } }],
    ['Driver payout records', Payout, {}],
    ['Ride invoices', Invoice, { booking: { $in: rideBookingIds } }],
    ['Ride reviews', Review, { bookingId: { $in: rideBookingIds } }],
    [
      'Ride-linked support tickets',
      SupportTicket,
      { booking: { $in: rideBookingIds } },
    ],
  ];
}

async function getCounts(deleteSpecs, session) {
  const counts = [];
  for (const [label, model, filter] of deleteSpecs) {
    const query = model.countDocuments(filter);
    if (session) query.session(session);
    counts.push({
      label,
      count: await query,
    });
  }
  return counts;
}

async function purgeData() {
  if (!process.env.MONGODB_URI) {
    throw new Error('MONGODB_URI is not set in the backend environment.');
  }
  if (execute && !confirmed) {
    throw new Error(
      'Deletion requires --confirm-production-delete-all-ride-and-payment-data.',
    );
  }
  if (execute && !expectedDbName) {
    throw new Error(
      'Deletion requires --confirm-db=<exact database name from the dry run>.',
    );
  }

  await mongoose.connect(process.env.MONGODB_URI);
  const databaseName = mongoose.connection.db.databaseName;

  console.log(`Database: ${databaseName}`);
  console.log(`Mode: ${execute ? 'DELETE' : 'DRY RUN (no changes)'}`);
  console.log('No backup will be created automatically.');
  console.log(
    'Only non-tour ride bookings and their linked records are removed; tour-package bookings and catalogue entries are preserved.',
  );
  console.log(
    'All driver payout records are removed. Customer, driver, vehicle-type, and notification documents are left untouched; driver wallet balances are left as-is.',
  );
  console.log('\nRecords in scope:');

  if (!execute) {
    const deleteSpecs = await getDeleteSpecs();
    const counts = await getCounts(deleteSpecs);
    for (const { label, count } of counts) {
      console.log(`- ${label}: ${count}`);
    }

    const preservedCounts = await Promise.all([
      Customer.countDocuments(),
      Driver.countDocuments(),
      VehicleType.countDocuments(),
      TourPackage.countDocuments(),
    ]);
    console.log('\nPreserved records:');
    console.log(`- Customers: ${preservedCounts[0]}`);
    console.log(`- Drivers: ${preservedCounts[1]}`);
    console.log(`- Vehicle types: ${preservedCounts[2]}`);
    console.log(`- Tour-package catalogue entries: ${preservedCounts[3]}`);
    console.log('\nDry run finished. No data was changed.');
    return;
  }

  if (databaseName !== expectedDbName) {
    throw new Error(
      `Database name mismatch: connected to "${databaseName}", but confirmation was for "${expectedDbName}".`,
    );
  }

  const session = await mongoose.startSession();
  try {
    let deletionCounts = [];
    await session.withTransaction(async () => {
      deletionCounts = [];
      const deleteSpecs = await getDeleteSpecs(session);
      for (const [label, model, filter] of deleteSpecs) {
        const result = await model.deleteMany(filter, { session });
        deletionCounts.push({ label, count: result.deletedCount });
      }
    });

    console.log('\nDeleted records:');
    for (const { label, count } of deletionCounts) {
      console.log(`- ${label}: ${count}`);
    }
    console.log('\nPurge completed.');
  } finally {
    await session.endSession();
  }
}

purgeData()
  .catch((error) => {
    console.error(`Purge failed: ${error.message}`);
    process.exitCode = 1;
  })
  .finally(async () => {
    if (mongoose.connection.readyState !== 0) {
      await mongoose.disconnect();
    }
  });
