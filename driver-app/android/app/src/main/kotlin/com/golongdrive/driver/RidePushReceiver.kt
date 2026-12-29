package com.golongdrive.driver

import android.content.Context
import android.content.Intent
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingReceiver

/** Receives driver ride data while Flutter is stopped or another app is open. */
class RidePushReceiver : FlutterFirebaseMessagingReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val bookingId = intent.getStringExtra("bookingId")
        val action = when (intent.getStringExtra("event")) {
            "offer" -> RideAlertService.ACTION_OFFER
            "taken" -> RideAlertService.ACTION_TAKEN
            "cancelled" -> RideAlertService.ACTION_CANCELLED
            else -> null
        }
        if (action != null && bookingId != null) {
            RideAlertService.dispatch(context, action, bookingId)
        }
        super.onReceive(context, intent)
    }
}
