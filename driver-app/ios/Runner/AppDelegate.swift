import Flutter
import UIKit
import GoogleMaps
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GMSServices.provideAPIKey("AIzaSyDCV--o3F41NBGrTA1c_2XwCXT6vopg2hw")
    let openRide = UNNotificationAction(identifier: "OPEN_RIDE",
                                        title: "View ride", options: [.foreground])
    let rideOffer = UNNotificationCategory(identifier: "RIDE_OFFER",
                                           actions: [openRide], intentIdentifiers: [], options: [])
    UNUserNotificationCenter.current().setNotificationCategories([rideOffer])
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
