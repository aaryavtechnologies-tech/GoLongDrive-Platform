const mongoose = require('mongoose');
const { dispatch } = require('../services/push.service');

const tips = Object.freeze([
  ['Ready for your next trip?', 'Check routes and ride options whenever you are ready.'],
  ['A smoother pickup', 'Choose a pickup point that is easy for your driver to find.'],
  ['Plan ahead', 'A few extra minutes can make pickup feel much easier.'],
  ['Keep trip details handy', 'Your ride details are available in the app.'],
  ['Travelling with bags?', 'Pick a vehicle with enough room for everyone and their luggage.'],
  ['Make pickup simple', 'Confirm your pickup address before requesting a ride.'],
  ['Explore at your pace', 'Open GoLongDrive when you are ready to plan a journey.'],
  ['Check your destination', 'Review the drop-off address before confirming a ride.'],
  ['Ride with confidence', 'Check your driver and vehicle details in the app.'],
  ['Before you set off', 'Keep your phone charged so trip updates reach you.'],
  ['Heading somewhere new?', 'Save the correct destination before booking.'],
  ['Meet your driver easily', 'Wait at the pickup point shown in your ride details.'],
  ['Keep your ride on track', 'Open the app for the latest status of your trip.'],
  ['A quick trip check', 'Review the fare and trip details before you confirm.'],
  ['Choose the right ride', 'Compare the available vehicle options for your trip.'],
  ['Share a clear pickup', 'Add a nearby landmark if your pickup point is hard to find.'],
  ['Travelling together?', 'Make sure your vehicle choice has room for your group.'],
  ['Stay informed', 'Your active ride details are always available in GoLongDrive.'],
  ['Make every stop count', 'Double-check your destination before the ride begins.'],
  ['Whenever you are ready', 'GoLongDrive is here to help plan your next ride.'],
]);

function hourKey(now) {
  return Math.floor(now.getTime() / 3600000);
}

function tipForHour(now) {
  return tips[hourKey(now) % tips.length];
}

async function sendHourlyCustomerTip(
  now = new Date(),
  collection = mongoose.connection.db.collection('scheduled_notifications'),
  send = dispatch,
) {
  const hour = hourKey(now);
  try {
    // The unique MongoDB _id permits only one server process to claim this hour.
    await collection.insertOne({ _id: `customer-tip-${hour}`, createdAt: now });
  } catch (error) {
    if (error.code === 11000) return false;
    throw error;
  }
  return send('customer', null, 'tip', null, tipForHour(now));
}

module.exports = { tips, hourKey, tipForHour, sendHourlyCustomerTip };
