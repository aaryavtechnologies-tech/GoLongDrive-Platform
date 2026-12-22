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
  ['Start with the right address', 'Check the street and area in your pickup details.'],
  ['A little planning helps', 'Look at your route before you request a ride.'],
  ['Keep your plans moving', 'Your next ride is a few taps away in GoLongDrive.'],
  ['Know where to meet', 'Check the pickup pin before heading outside.'],
  ['Give yourself time', 'Allow extra time when roads may be busy.'],
  ['Check the vehicle', 'Match the vehicle details in the app before you get in.'],
  ['Take a moment to review', 'Confirm the trip date and time before booking.'],
  ['Travelling early?', 'Prepare your pickup location before your trip begins.'],
  ['Going farther?', 'Review the route and destination for a longer journey.'],
  ['Keep plans flexible', 'Open the app to see your current ride options.'],
  ['Your trip, your details', 'Find pickup and drop-off information in My Rides.'],
  ['Pack for the journey', 'Bring the essentials you will want during your ride.'],
  ['A clear meeting point', 'Pick a safe, easy-to-see place for your driver to stop.'],
  ['Check before you confirm', 'Make sure your pickup and destination are in the right order.'],
  ['Travel with less guesswork', 'Look at the ride details before you leave.'],
  ['Make room for everyone', 'Consider passengers and bags when choosing a vehicle.'],
  ['Keep your phone nearby', 'Ride updates can help you find your driver.'],
  ['A simpler handoff', 'Be ready at the pickup point when your driver arrives.'],
  ['Details make a difference', 'Review your booking summary before confirming.'],
  ['Plan the last mile', 'Check that your drop-off pin is where you want to arrive.'],
  ['Stay on the same page', 'Use the app to follow the latest trip status.'],
  ['New plans today?', 'See the available ride choices when you are ready.'],
  ['Before the pickup', 'Check your driver name and vehicle in the app.'],
  ['A comfortable start', 'Choose a pickup spot with space to board safely.'],
  ['Keep addresses accurate', 'Small address corrections can make pickup easier.'],
  ['Travel on your schedule', 'Plan your ride with enough time for the journey.'],
  ['Heading home?', 'Confirm the drop-off address before you book.'],
  ['Look over the fare', 'Review the displayed trip price before confirming.'],
  ['Find the right fit', 'Choose a vehicle suited to your group and luggage.'],
  ['Check your ride status', 'Open My Rides for the latest booking information.'],
  ['Ready when you are', 'Start planning your next journey in GoLongDrive.'],
  ['Make pickup easy', 'Use a nearby landmark to clarify a difficult address.'],
  ['Know your route', 'Review where the trip starts and ends before you go.'],
  ['Prepare for the road', 'Keep your belongings together before your driver arrives.'],
  ['Confirm before boarding', 'Match the driver and vehicle to your booking details.'],
  ['A good trip starts here', 'Double-check your pickup point in the app.'],
  ['Travelling with family?', 'Choose a vehicle that fits your whole group.'],
  ['Keep the details close', 'Your trip information is available whenever you open the app.'],
  ['One last check', 'Review your booking details before the ride begins.'],
  ['Where to next?', 'Open GoLongDrive whenever you are ready to travel.'],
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
