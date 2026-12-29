# Live ride tracking development check

The tracking simulator runs only in Flutter debug builds. It never uploads a
location or changes a booking. It follows points from the real road route used
by the active ride map:

```powershell
cd user-app
flutter run --dart-define=SIMULATE_RIDE_LOCATION=true
```

Open an assigned test ride. The marker advances along that ride's route every
two seconds. Remove the define for real GPS checks. Release builds ignore it.

For a two-phone check, install the current backend and driver build, sign in
as the assigned driver and passenger, accept a test ride, then leave the
driver app for a navigation app. The driver online notification must remain
visible. Check that the passenger sees measured positions and the remaining
road route, then cancel or complete the ride and confirm sharing stops.
