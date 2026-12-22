package com.golongdrive.driver

import android.app.NotificationChannel
import android.app.NotificationManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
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
