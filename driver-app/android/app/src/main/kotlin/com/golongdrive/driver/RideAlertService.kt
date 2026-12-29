package com.golongdrive.driver

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.content.res.ColorStateList
import android.media.MediaPlayer
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.*
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.*
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.ArrayDeque
import java.util.concurrent.Executors

/** The online foreground service owns the overlay, its sound and its queue. */
class RideAlertService : Service() {
    companion object {
        const val CHANNEL_SERVICE = "golongdrive_driver_online"
        const val CHANNEL_FALLBACK = "golongdrive_ride_fallback"
        const val ACTION_OFFER = "com.golongdrive.driver.OFFER"
        const val ACTION_TAKEN = "com.golongdrive.driver.TAKEN"
        const val ACTION_CANCELLED = "com.golongdrive.driver.CANCELLED"
        const val ACTION_STOP = "com.golongdrive.driver.STOP"
        const val EXTRA_BOOKING = "bookingId"
        const val PREFS = "ride_alert_native"
        const val ONLINE = "online"
        const val API = "api"
        @Volatile var active: RideAlertService? = null

        fun isOnline(context: Context) = context.getSharedPreferences(PREFS, MODE_PRIVATE)
            .getBoolean(ONLINE, false)

        fun unlocked(context: Context): Boolean {
            val power = context.getSystemService(POWER_SERVICE) as PowerManager
            val keys = context.getSystemService(KEYGUARD_SERVICE) as KeyguardManager
            return power.isInteractive && !keys.isKeyguardLocked
        }

        fun dispatch(context: Context, action: String, bookingId: String) {
            if (!isOnline(context) || bookingId.isBlank()) return
            val service = active
            if (service != null) {
                service.onRideEvent(action, bookingId)
            } else if (action == ACTION_OFFER && unlocked(context)) {
                // Android may prevent restarting a foreground service from an FCM
                // callback. A normal notification is the safe fallback.
                fallback(context, bookingId)
            }
        }

        fun fallback(context: Context, bookingId: String) {
            if (!isOnline(context) || !unlocked(context) ||
                Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
            val manager = context.getSystemService(NotificationManager::class.java)
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("openOffer", bookingId)
            }
            val pending = PendingIntent.getActivity(context, bookingId.hashCode(), intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            manager.notify(bookingId.hashCode(), NotificationCompat.Builder(context, CHANNEL_FALLBACK)
                .setSmallIcon(R.drawable.ic_ride_notification)
                .setContentTitle("New ride request")
                .setContentText("Open GoLongDrive Driver to review the ride")
                .setContentIntent(pending).setAutoCancel(true).build())
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val queue = ArrayDeque<String>()
    private val seen = mutableSetOf<String>()
    private var current: String? = null
    private var currentMongoId: String? = null
    private var currentIsCityRide = false
    private var overlay: View? = null
    private var sound: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var countdown: Runnable? = null
    private var closeLater: Runnable? = null
    private var secondsLeft = 0
    private var accepting = false
    private var progress: ProgressBar? = null
    private var timer: TextView? = null
    private var message: TextView? = null
    private var acceptButton: Button? = null
    private var dismissButton: Button? = null
    private var activeRideId: String? = null
    private var gpsStarted = false
    private var lastGpsSentAt = 0L
    private val locationManager by lazy { getSystemService(LOCATION_SERVICE) as LocationManager }
    private val locationListener = LocationListener { location -> sendMeasuredLocation(location) }
    private val trackingPoll = object : Runnable {
        override fun run() {
            if (!isOnline(this@RideAlertService)) return
            worker.execute {
                val response = request("GET", "/driver/bookings/rides/current")
                val ride = response.second?.optJSONObject("data")?.optJSONObject("ride")
                main.post {
                    if (response.first == 200) {
                        activeRideId = ride?.optString("bookingId")?.takeIf { it.isNotBlank() }
                    }
                    // Keep an online, available driver's position fresh even when
                    // Flutter is backgrounded or the dashboard is disposed.
                    startGps()
                }
            }
            main.postDelayed(this, 20000)
        }
    }

    private fun hasLocationPermission() =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun startGps() {
        if (gpsStarted || !hasLocationPermission()) return
        try {
            var registered = false
            if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED &&
                locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                locationManager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 15000, 0f,
                    locationListener, Looper.getMainLooper())
                registered = true
            }
            if (locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                locationManager.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 15000, 0f,
                    locationListener, Looper.getMainLooper())
                registered = true
            }
            gpsStarted = registered
        } catch (_: SecurityException) { stopGps() }
    }

    private fun stopGps() {
        try { locationManager.removeUpdates(locationListener) } catch (_: SecurityException) {}
        gpsStarted = false
    }

    private fun sendMeasuredLocation(location: Location) {
        val now = System.currentTimeMillis()
        if (!location.hasAccuracy() || location.accuracy > 100f ||
            location.time < now - 60000 || location.time > now + 5000 ||
            now - lastGpsSentAt < 4000) return
        lastGpsSentAt = now
        val ride = activeRideId
        val heading = if (location.hasBearing()) location.bearing else 0f
        val payload = if (ride == null) {
            JSONObject().put("lat", location.latitude).put("lng", location.longitude)
                .put("heading", heading)
        } else {
            JSONObject().put("latitude", location.latitude)
                .put("longitude", location.longitude).put("heading", heading)
                .put("accuracy", location.accuracy).put("timestamp", location.time)
        }
        worker.execute {
            if (ride == null) request("POST", "/driver/location", payload)
            else request("POST", "/driver/bookings/rides/${android.net.Uri.encode(ride)}/location", payload)
        }
    }
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF ||
                intent?.action == Intent.ACTION_USER_PRESENT && !unlocked(this@RideAlertService)) {
                main.post { queue.clear(); hideAndNext() }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        active = this
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL_SERVICE,
                "Driver is online", NotificationManager.IMPORTANCE_LOW))
            manager.createNotificationChannel(NotificationChannel(CHANNEL_FALLBACK,
                "Ride requests", NotificationManager.IMPORTANCE_DEFAULT))
        }
        registerReceiver(screenReceiver, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        })
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP || !isOnline(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        val open = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(this, CHANNEL_SERVICE)
            .setSmallIcon(R.drawable.ic_ride_notification)
            .setContentTitle("GoLongDrive Driver is online")
            .setContentText("Ready for ride requests")
            .setOngoing(true).setContentIntent(open).build()
        val special = if (Build.VERSION.SDK_INT >= 34)
            android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
        val locationType = if (hasLocationPermission())
            android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(4101, notification, special or locationType)
            else startForeground(4101, notification)
        } catch (_: SecurityException) {
            if (Build.VERSION.SDK_INT >= 29) startForeground(4101, notification, special)
            else startForeground(4101, notification)
        }
        main.removeCallbacks(trackingPoll)
        main.post(trackingPoll)
        intent?.getStringExtra(EXTRA_BOOKING)?.let { onRideEvent(intent.action ?: ACTION_OFFER, it) }
        return START_STICKY
    }

    fun onRideEvent(action: String, bookingId: String) = main.post {
        if (!isOnline(this)) return@post
        when (action) {
            ACTION_OFFER -> {
                if (!unlocked(this) || !seen.add(bookingId)) return@post
                queue.addLast(bookingId)
                showNext()
            }
            ACTION_TAKEN, ACTION_CANCELLED -> {
                queue.remove(bookingId)
                seen.add(bookingId)
                if (current == bookingId) {
                    showResult(if (action == ACTION_TAKEN)
                        "Someone is already accepting this ride" else "Ride cancelled")
                }
            }
        }
    }

    private fun showNext() {
        if (current != null || queue.isEmpty() || !unlocked(this)) return
        val id = queue.removeFirst()
        current = id
        worker.execute {
            val response = request("GET", "/driver/bookings/rides/$id")
            main.post {
                if (current != id || !unlocked(this) || !isOnline(this)) {
                    if (current == id) hideAndNext()
                    return@post
                }
                val booking = response.second?.optJSONObject("data")?.optJSONObject("booking")
                val expiry = booking?.optString("offerExpiresAt")?.let {
                    try { java.time.Instant.parse(it).toEpochMilli() } catch (_: Exception) { 0L }
                } ?: 0L
                if (response.first == 0 || response.first == 401) fallback(this, id)
                if (response.first != 200 || booking?.optString("rideStatus") != "Searching Driver" ||
                    expiry <= System.currentTimeMillis()) {
                    hideAndNext()
                    return@post
                }
                currentMongoId = booking.optString("_id")
                currentIsCityRide = booking.optString("tripType").equals("City Ride", true) ||
                    booking.optBoolean("isShortRide") ||
                    booking.optString("bookingType").equals("city_ride", true)
                if (Settings.canDrawOverlays(this)) showOverlay(booking)
                else { fallback(this, id); hideAndNext() }
            }
        }
    }

    private fun request(method: String, path: String, body: JSONObject? = null): Pair<Int, JSONObject?> {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val base = prefs.getString(API, "https://api.golongdrive.online/api/v1")!!.trimEnd('/')
        val token = RideAlertSecrets.access(this) ?: getSharedPreferences(
            "FlutterSharedPreferences", MODE_PRIVATE)
            .getString("flutter.driver_auth_token", null) ?: return Pair(401, null)
        val first = requestOnce(base, method, path, token, body)
        if (first.first != 401) return first
        val renewed = refreshAccessToken(base) ?: return first
        return requestOnce(base, method, path, renewed, body)
    }

    private fun requestOnce(base: String, method: String, path: String,
                            token: String, body: JSONObject? = null): Pair<Int, JSONObject?> {
        return try {
            val connection = URL(base + path).openConnection() as HttpURLConnection
            connection.requestMethod = method
            connection.setRequestProperty("Authorization", "Bearer $token")
            connection.setRequestProperty("Accept", "application/json")
            connection.connectTimeout = 5000
            connection.readTimeout = 5000
            if (method == "POST") {
                connection.setRequestProperty("Content-Type", "application/json")
                connection.doOutput = true
                connection.outputStream.use { it.write((body?.toString() ?: "{}").toByteArray()) }
            }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.bufferedReader()?.use { it.readText() }
            connection.disconnect()
            Pair(code, body?.let { JSONObject(it) })
        } catch (_: Exception) { Pair(0, null) }
    }

    private fun refreshAccessToken(base: String): String? {
        val refresh = RideAlertSecrets.refresh(this) ?: return null
        return try {
            val connection = URL("$base/auth/refresh-token").openConnection() as HttpURLConnection
            connection.requestMethod = "POST"
            connection.setRequestProperty("Content-Type", "application/json")
            connection.connectTimeout = 5000
            connection.readTimeout = 5000
            connection.doOutput = true
            val body = JSONObject().put("refreshToken", refresh).toString()
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            if (connection.responseCode != 200) {
                connection.disconnect()
                return null
            }
            val response = JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
            connection.disconnect()
            response.optJSONObject("data")?.optString("accessToken")
                ?.takeIf { it.isNotBlank() }?.also { RideAlertSecrets.setAccess(this, it) }
        } catch (_: Exception) { null }
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun label(text: String, size: Float, bold: Boolean = false): TextView = TextView(this).apply {
        this.text = text
        textSize = size
        setTextColor(Color.rgb(18, 33, 53))
        if (bold) typeface = Typeface.DEFAULT_BOLD
    }
    private fun rounded(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color); cornerRadius = dp(radius).toFloat()
    }

    private fun showOverlay(booking: JSONObject) {
        if (!unlocked(this)) { hideAndNext(); return }
        val window = getSystemService(WINDOW_SERVICE) as WindowManager
        val blue = Color.rgb(34, 86, 212)
        val ink = Color.rgb(20, 67, 156)
        val muted = Color.rgb(93, 120, 166)
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(16), dp(18), dp(18))
            background = rounded(Color.WHITE, 24)
            elevation = dp(12).toFloat()
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(label("New ride request", 20f, true).apply {
            setTextColor(ink)
        }, LinearLayout.LayoutParams(0, -2, 1f))
        header.addView(label("×", 25f).apply {
            gravity = Gravity.CENTER
            setTextColor(blue)
            contentDescription = "Close ride alert"
            background = rounded(Color.rgb(233, 239, 252), 21)
            setOnClickListener { hideAndNext() }
        }, LinearLayout.LayoutParams(dp(42), dp(42)))
        card.addView(header)
        val fare = booking.optDouble("finalFare", booking.optDouble("estimatedFare", 0.0))
        card.addView(label("₹${fare.toInt()}", 34f, true).apply {
            setTextColor(ink)
            setPadding(0, dp(5), 0, 0)
        })
        val tripKm = booking.optDouble("estimatedDistance", 0.0)
        val duration = booking.optInt("estimatedDuration", 0)
        val tripSummary = "${"%.1f".format(tripKm)} km trip" +
            if (duration > 0) "  •  ~$duration min" else ""
        card.addView(label(tripSummary, 14f, true).apply {
            setTextColor(muted)
            setPadding(0, 0, 0, dp(12))
        })
        val addressScroll = ScrollView(this).apply { isVerticalScrollBarEnabled = true }
        val addresses = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        fun addAddress(title: String, address: String, color: Int) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, dp(8), 0, dp(8))
            }
            row.addView(label(if (title == "PICKUP") "●" else "■", 18f, true).apply {
                setTextColor(color)
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            },
                LinearLayout.LayoutParams(dp(28), -2))
            val copy = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            copy.addView(label(title, 11f, true).apply {
                setTextColor(muted); letterSpacing = 0.05f
            })
            copy.addView(label(address.ifBlank { "Location unavailable" }, 15f, true).apply {
                setTextColor(ink)
                setLineSpacing(dp(2).toFloat(), 1f)
            })
            row.addView(copy, LinearLayout.LayoutParams(0, -2, 1f))
            addresses.addView(row, LinearLayout.LayoutParams(-1, -2))
            if (title == "PICKUP") {
                addresses.addView(View(this).apply {
                    background = rounded(Color.rgb(160, 182, 226), 1)
                }, LinearLayout.LayoutParams(dp(2), dp(12)).apply {
                    leftMargin = dp(13)
                })
            }
        }
        addAddress("PICKUP", booking.optString("pickupAddress", ""), blue)
        addAddress("DROP-OFF", booking.optString("dropAddress", ""), blue)
        addressScroll.addView(addresses)
        card.addView(addressScroll, LinearLayout.LayoutParams(-1,
            minOf(dp(210), (resources.displayMetrics.heightPixels * 0.28).toInt())))
        message = label("", 15f, true).apply {
            setTextColor(Color.rgb(180, 45, 42))
            setPadding(0, dp(8), 0, dp(4))
        }.also { card.addView(it) }
        timer = label("Alert closes in 10 s", 13f, true).apply {
            setTextColor(blue)
            setPadding(0, dp(9), 0, dp(5))
        }.also { card.addView(it) }
        progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 10; progress = 10
            progressTintList = ColorStateList.valueOf(blue)
            progressBackgroundTintList = ColorStateList.valueOf(Color.rgb(223, 229, 237))
            card.addView(this)
        }
        acceptButton = Button(this).apply {
            text = "Accept"
            textSize = 16f
            isAllCaps = false
            setTextColor(Color.WHITE)
            background = rounded(blue, 14)
            setOnClickListener { accept() }
        }.also { card.addView(it, LinearLayout.LayoutParams(-1, dp(54)).apply {
            topMargin = dp(12)
        }) }
        dismissButton = Button(this).apply {
            text = "Dismiss"
            textSize = 16f
            isAllCaps = false
            setTextColor(blue)
            background = rounded(Color.rgb(233, 239, 252), 14)
            setOnClickListener { hideAndNext() }
        }.also { card.addView(it, LinearLayout.LayoutParams(-1, dp(48)).apply {
            topMargin = dp(8)
        }) }
        val params = WindowManager.LayoutParams(-1, -2,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            android.graphics.PixelFormat.TRANSLUCENT).apply {
            gravity = Gravity.TOP
            val statusId = resources.getIdentifier("status_bar_height", "dimen", "android")
            val inset = if (statusId != 0) resources.getDimensionPixelSize(statusId) else dp(24)
            y = inset + dp(16)
            width = resources.displayMetrics.widthPixels - dp(24)
        }
        try { window.addView(card, params); overlay = card } catch (_: Exception) {
            fallback(this, current ?: return); hideAndNext(); return
        }
        sound = try { MediaPlayer.create(this, R.raw.ride_request)?.apply {
            isLooping = true; start()
        } } catch (_: Exception) { null }
        vibrator = getSystemService(VIBRATOR_SERVICE) as Vibrator
        if (Build.VERSION.SDK_INT >= 26) {
            vibrator?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 280, 300, 280), 0))
        } else {
            @Suppress("DEPRECATION")
            vibrator?.vibrate(longArrayOf(0, 280, 300, 280), 0)
        }
        secondsLeft = 10
        val tick = object : Runnable {
            override fun run() {
                if (overlay == null) return
                if (!unlocked(this@RideAlertService)) { hideAndNext(); return }
                secondsLeft--
                timer?.text = "Alert closes in $secondsLeft s"
                progress?.progress = secondsLeft
                if (secondsLeft <= 0) hideAndNext() else main.postDelayed(this, 1000)
            }
        }
        countdown = tick
        main.postDelayed(tick, 1000)
    }

    private fun accept() {
        if (accepting || currentMongoId.isNullOrBlank()) return
        accepting = true
        acceptButton?.isEnabled = false
        acceptButton?.text = "Accepting…"
        stopAlert()
        val id = current
        val mongo = currentMongoId
        val isCityRide = currentIsCityRide
        worker.execute {
            val result = request("POST", "/driver/bookings/rides/$mongo/accept")
            main.post {
                if (current != id) return@post
                if (result.first == 200) {
                    hideAndNext()
                    startActivity(Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                        if (isCityRide) putExtra("openCityRide", mongo)
                        else putExtra("openActiveRide", true)
                    })
                } else {
                    val reason = result.second?.optString("message")?.takeIf { it.isNotBlank() }
                        ?: if (result.first == 0) "Connection failed. Open the app to check this ride."
                        else "Ride could not be accepted."
                    showResult(reason)
                }
            }
        }
    }

    private fun showResult(text: String) {
        if (overlay == null) { hideAndNext(); return }
        stopAlert()
        accepting = true
        acceptButton?.isEnabled = false
        acceptButton?.visibility = View.GONE
        dismissButton?.visibility = View.GONE
        timer?.visibility = View.GONE
        progress?.visibility = View.GONE
        message?.text = text
        closeLater?.let { main.removeCallbacks(it) }
        closeLater = Runnable { hideAndNext() }.also { main.postDelayed(it, 2000) }
    }

    private fun stopAlert() {
        countdown?.let { main.removeCallbacks(it) }; countdown = null
        sound?.stop(); sound?.release(); sound = null
        vibrator?.cancel(); vibrator = null
    }

    private fun hideAndNext() {
        stopAlert()
        closeLater?.let { main.removeCallbacks(it) }; closeLater = null
        overlay?.let { try { (getSystemService(WINDOW_SERVICE) as WindowManager).removeView(it) }
            catch (_: Exception) {} }
        overlay = null; current = null; currentMongoId = null; currentIsCityRide = false
        accepting = false
        timer = null; progress = null; message = null; acceptButton = null; dismissButton = null
        showNext()
    }

    override fun onDestroy() {
        active = null
        main.removeCallbacks(trackingPoll)
        activeRideId = null
        stopGps()
        queue.clear()
        hideAndNext()
        unregisterReceiver(screenReceiver)
        worker.shutdownNow()
        super.onDestroy()
    }
    override fun onBind(intent: Intent?) = null
}
