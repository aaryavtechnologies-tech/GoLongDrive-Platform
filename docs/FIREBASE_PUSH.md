# GoLongDrive push notifications

The backend sends visible Firebase Cloud Messaging (FCM) alerts. Android and iOS display these when the app is suspended or closed. While the app is open, existing live ride events continue and FCM shows a banner. Taps open the relevant app screen and fetch current authenticated data. A tap never accepts a ride. Driver offers have a ten-second acceptance deadline and expire at FCM after ten seconds. Travel tips expire after two hours and other events after one hour. Android uses a high importance New ride requests channel with a dedicated sound. Ride updates use a separate high importance channel. If another driver accepts first, connected drivers see the request close and registered devices receive an updated notification.

Customer devices also receive one travel tip every two hours, at even UTC hours. Two hundred messages rotate in order and repeat after four hundred hours. The backend stores a unique send record for each two-hour window in MongoDB so multiple server processes do not send duplicates. Tips go only to registered customer devices and use the separate Android Travel tips channel at default importance. Customers can silence that channel in Android settings while keeping Ride updates enabled. The scheduler starts with the backend and requires its Firebase project configuration and MongoDB connection.

## Configure one Firebase project

Register the two apps separately in the same Firebase project. Use these identifiers for both Android package names and iOS bundle IDs.

| Folder | Identifier |
| --- | --- |
| driver-app | com.golongdrive.driver |
| user-app | com.golongdrive.userapp |

In each app's existing .env file add the values below. Keep the API and socket URLs. Use plain values on separate lines without quotes or inline comments. The project ID and sender ID are common. Each platform and app has its own app ID and client API key. Mobile .env files are packaged in the apps. Never put private credentials in them.

| Variable | Value |
| --- | --- |
| FIREBASE_PROJECT_ID | Android google-services.json → project_info.project_id |
| FIREBASE_MESSAGING_SENDER_ID | project_info.project_number |
| FIREBASE_ANDROID_APP_ID | Matching client → client_info.mobilesdk_app_id |
| FIREBASE_ANDROID_API_KEY | Matching client → api_key[0].current_key |
| FIREBASE_IOS_APP_ID | That app's GoogleService-Info.plist → GOOGLE_APP_ID |
| FIREBASE_IOS_API_KEY | That app's plist → API_KEY |

The Android build generates Firebase startup resources from .env. The shared Flutter package reads the same values. No Google Services Gradle plugin or client JSON file is required. Leave the iOS values blank for Android-only builds. Rebuild after configuring each app. Keep the packages/golongdrive_push directory in the checkout alongside both apps.

For iOS, enable Push Notifications for each App ID, configure the matching provisioning profiles in Xcode and upload the APNs authentication key to Firebase project settings under Cloud Messaging. The passenger app now targets iOS 15.0 or later. The driver app remains on 15.5 or later. Use a physical iPhone for delivery testing.

## Configure the backend

Enable Firebase Cloud Messaging API (HTTP v1). Give the runtime identity permission to send FCM messages on this project. Set in the backend deployment environment or backend/.env:

```dotenv
FIREBASE_PROJECT_ID=your-project-id
GOOGLE_APPLICATION_CREDENTIALS=/absolute/private/path/firebase-adminsdk.json
```

Prefer Application Default Credentials through a managed runtime identity where available and omit GOOGLE_APPLICATION_CREDENTIALS in that case. On a VPS, keep the service account JSON outside the repository and web root, readable only by the backend service account. Mount it read-only for containers. Do not commit it. Install dependencies with npm ci in backend and restart the production service with the updated environment. Missing FIREBASE_PROJECT_ID disables sending. Missing mobile configuration skips registration. Existing API and socket features continue.

## SDK compatibility

The shared client uses FCM registration tokens with Firebase Admin's sendEachForMulticast. FlutterFire 17 marks getToken, onTokenRefresh and deleteToken deprecated. Migrate both sides together when adopting Firebase Installation ID targeting. Do not send an installation ID to the current token endpoint.

## Verify after deployment

1. Deploy backend first. Build each Flutter app from its own folder with flutter pub get and flutter build appbundle --release. Use unused version codes for Play uploads and existing signing configurations. Existing AABs predate push support.
2. Install both new builds. Sign in, reach the dashboard or passenger home, allow notifications, and check that the pushdevices collection contains the corresponding role and account. Avoid logging device tokens. One row is maintained per token. Account changes rebind the token, logout requests removal and token deletion, and stale registrations expire after 90 days.
3. Put an approved test driver online and available. Lock the driver phone. Create a matching test ride with the passenger app. Check the notification and open the request. Accept it only if designated for testing. Check that a different driver receives no private status updates.
4. Lock the passenger device and test acceptance, arrival, trip start, payment and cancellation on test bookings. Check both background and closed-app delivery. Reopen the app from an alert, then retest with a different account on the same phone.
5. Deny notifications and confirm ordinary ride features remain usable. Re-enable access in phone notification settings. Android force-stop requires reopening the app. OS notification settings, Focus, lock screen settings, network and power management can delay or hide alerts. FCM delivery is best effort. Always check the current booking status.

See [Flutter FCM setup](https://firebase.google.com/docs/cloud-messaging/flutter/client), [receiving messages](https://firebase.google.com/docs/cloud-messaging/flutter/receive) and [Admin SDK credentials](https://firebase.google.com/docs/admin/setup).
