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
  ['Choose a visible pickup', 'A well-lit meeting point can be easier to find after dark.'],
  ['Check the road side', 'Choose a pickup spot where your driver can stop safely.'],
  ['Keep the entrance clear', 'Meet your driver where vehicles can reach you.'],
  ['Watch for trip updates', 'Check the app as your pickup time approaches.'],
  ['Start with the map', 'Use the map pin to confirm your exact pickup point.'],
  ['Set the right destination', 'Check the building or landmark near your drop-off.'],
  ['Travelling after dark?', 'Share your trip plans with someone you trust.'],
  ['Keep essentials close', 'Carry your phone, wallet, and keys where you can reach them.'],
  ['Check your pickup notes', 'A short landmark can help describe a busy location.'],
  ['Arriving at a station?', 'Pick a clear exit or gate for your meeting point.'],
  ['Leaving an airport?', 'Check the pickup zone before requesting your ride.'],
  ['Travelling with children?', 'Plan the seating and space your group needs.'],
  ['Taking a longer ride?', 'Bring water and anything you may need on the way.'],
  ['Confirm your trip time', 'Check the scheduled date when planning ahead.'],
  ['Give drivers clear details', 'Accurate pickup information makes finding you easier.'],
  ['Know the vehicle type', 'Review your choice before you confirm the booking.'],
  ['Keep an eye on the fare', 'Check the amount shown in your booking details.'],
  ['Meeting at a large venue?', 'Choose a specific entrance for pickup.'],
  ['Avoid a rushed start', 'Gather your bags before your driver arrives.'],
  ['Check the route preview', 'Make sure the map points to the place you want to go.'],
  ['A better city pickup', 'Choose a spot away from heavy traffic when possible.'],
  ['Plan for busy streets', 'Allow extra travel time during peak hours.'],
  ['Keep your booking handy', 'Open My Rides when you need trip information.'],
  ['Review your driver details', 'The app shows who is assigned to your ride.'],
  ['Check before you leave', 'Make sure you have everything before ending your trip.'],
  ['Take a calm start', 'Wait in a safe place until your driver arrives.'],
  ['Going to an appointment?', 'Plan a little buffer around your arrival time.'],
  ['A clear drop-off helps', 'Set the entrance or landmark closest to your destination.'],
  ['Travelling in a group?', 'Check the passenger space before selecting a vehicle.'],
  ['Have a change of plans?', 'Review your current booking status in the app.'],
  ['Keep trip information current', 'Use the latest ride details shown in GoLongDrive.'],
  ['Check the pickup area', 'A nearby landmark can make crowded places easier to navigate.'],
  ['Prepare for the weather', 'Bring what you need for the walk to your pickup point.'],
  ['Look for the right car', 'Match the vehicle information before boarding.'],
  ['Ready at the right place', 'Use the pickup pin to find your meeting point.'],
  ['Review every detail', 'Check addresses, vehicle choice, and fare together.'],
  ['Keep your plans organized', 'Your ride history is available in My Rides.'],
  ['Make your arrival easier', 'Choose a drop-off spot close to your final stop.'],
  ['Stay connected on the way', 'Keep enough battery for important trip updates.'],
  ['Your next journey', 'Open GoLongDrive to plan it when the time is right.'],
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
