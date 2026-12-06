# City rides — frontend handoff

Open **Home → Book a city ride**. The rider screen is connected to the city-ride API and socket events, with UI for:

1. pickup and destination selection;
2. Mini / Sedan / XL selection;
3. fare and Cash / UPI review;
4. driver search;
5. driver assigned and approaching;
6. driver arrived with PIN, call and message actions;
7. trip in progress with ETA, progress and SOS affordance;
8. completion receipt and 1–5 star rating.

The driver app includes the matching request feed, accept/ignore actions, navigation to pickup, arrived state, PIN verification, active trip, completion, cancellation and local history. Seven demo requests keep the feed testable when the API is unavailable. Its service already attempts live driver endpoints and falls back to the demo feed.

## Backend connection points

The rider implementation uses the authenticated booking and socket layers for:

- create city booking: send pickup/drop coordinates, vehicle type, payment method and `bookingType: local`;
- matching: map `Searching Driver` to the searching UI;
- driver assignment: map `Driver Assigned` / `Driver Accepted` / `Confirmed` to the assigned UI and provide driver + vehicle data;
- arrival: map `Driver Arriving` and the driver-arrived event to the appropriate state;
- trip lifecycle: map `Trip Started`, `Trip Completed`, and cancellation events;
- actions: connect call, message, SOS, cancellation, payment confirmation and rating submission;
- live values: replace sample map, route, fare, ETA, PIN and receipt identifiers.

Driver integration is concentrated in `lib/features/city_rides/city_rides_service.dart`. Rider state rendering is in `lib/screens/city_ride/city_ride_screen.dart`; its `_Step` values are the UI mapping targets for API responses and socket events.

## Rider route and service availability

The rider city-ride screen requests road geometry from `POST /maps/route` independently of the city-ride fare endpoint, then draws the returned polyline and fits the map to the full route. If `POST /city-rides/estimate` is unavailable, the screen keeps the map route visible, shows approximate Auto/Car fare tiers, and labels those fares as estimates. If `GET /city-rides/nearby-drivers` returns 404, the screen shows that live driver availability is unavailable and pauses automatic retries until the rider manually refreshes.

Deploy the backend city-ride router under `/api/v1/city-rides` to restore live fares, nearby drivers, and booking. The client fallback does not replace those backend booking endpoints.

## Frontend validation

- `flutter analyze --no-pub`
- `flutter test --no-pub`
- Rider widget coverage includes routing, validation, vehicle/payment choice, matching, assigned, arrived, in-progress, completion, rating, cancellation, dark mode, compact width and enlarged text.
- Driver widget coverage includes request mapping without PIN exposure and the complete accept → arrive → PIN → start → complete lifecycle.
