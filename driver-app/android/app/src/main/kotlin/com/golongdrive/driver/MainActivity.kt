package com.golongdrive.driver

import android.app.NotificationChannel
import android.app.NotificationManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.PowerManager
import android.provider.Settings
import android.content.Context
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingRoute: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "golongdrive/ride_overlay")
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "setOnline" -> {
                    val online = call.argument<Boolean>("online") == true
                    val api = call.argument<String>("api") ?: "https://api.golongdrive.online/api/v1"
                    getSharedPreferences(RideAlertService.PREFS, MODE_PRIVATE).edit()
                        .putBoolean(RideAlertService.ONLINE, online)
                        .putString(RideAlertService.API, api).apply()
                    if (online) ContextCompat.startForegroundService(this,
                        Intent(this, RideAlertService::class.java))
                    else stopService(Intent(this, RideAlertService::class.java))
                    result.success(null)
                }
                "permissions" -> {
                    val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                    val notifications = if (android.os.Build.VERSION.SDK_INT >= 33)
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                        else true
                    result.success(mapOf(
                        "overlay" to Settings.canDrawOverlays(this),
                        "notifications" to notifications,
                        "location" to (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
                            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED),
                        "gps" to ((getSystemService(Context.LOCATION_SERVICE) as android.location.LocationManager)
                            .isProviderEnabled(android.location.LocationManager.GPS_PROVIDER)),
                        "battery" to power.isIgnoringBatteryOptimizations(packageName)))
                }
                "openSetting" -> {
                    val intent = when (call.argument<String>("kind")) {
                        "overlay" -> Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            android.net.Uri.parse("package:$packageName"))
                        "notifications" -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        "battery" -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        "gps" -> Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                        else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            android.net.Uri.parse("package:$packageName"))
                    }
                    startActivity(intent)
                    result.success(null)
                }
                "takeRoute" -> { result.success(pendingRoute); pendingRoute = null }
                "setTokens" -> {
                    call.argument<String>("access")?.let { RideAlertSecrets.setAccess(this, it) }
                    call.argument<String>("refresh")?.let { RideAlertSecrets.setRefresh(this, it) }
                    result.success(null)
                }
                "clearTokens" -> {
                    RideAlertSecrets.clear(this)
                    result.success(null)
                }
                "offer" -> {
                    RideAlertService.dispatch(this, RideAlertService.ACTION_OFFER,
                        call.argument<String>("bookingId") ?: "")
                    result.success(null)
                }
                "taken" -> {
                    RideAlertService.dispatch(this, RideAlertService.ACTION_TAKEN,
                        call.argument<String>("bookingId") ?: "")
                    result.success(null)
                }
                "cancelled" -> {
                    RideAlertService.dispatch(this, RideAlertService.ACTION_CANCELLED,
                        call.argument<String>("bookingId") ?: "")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        pendingRoute = routeFrom(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        pendingRoute = routeFrom(intent)
        pendingRoute?.let { channel?.invokeMethod("openRoute", it) }
    }

    private fun routeFrom(intent: Intent?): String? = when {
        !intent?.getStringExtra("openCityRide").isNullOrBlank() ->
            "city:${intent?.getStringExtra("openCityRide")}"
        intent?.getBooleanExtra("openActiveRide", false) == true -> "active"
        intent?.getStringExtra("openOffer") != null -> "offer:${intent.getStringExtra("openOffer")}"
        else -> null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                "golongdrive_updates", "Ride updates", NotificationManager.IMPORTANCE_HIGH
            )
            channel.enableVibration(true)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
            val requests = NotificationChannel(
                "golongdrive_ride_requests_v2", "New ride requests", NotificationManager.IMPORTANCE_HIGH
            )
            requests.enableVibration(true)
            requests.setSound(
                Uri.parse("android.resource://$packageName/${R.raw.ride_request}"),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
                    .build()
            )
            getSystemService(NotificationManager::class.java).createNotificationChannel(requests)
        }
    }
}
