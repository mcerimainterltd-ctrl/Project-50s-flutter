package com.xamepage.app

import android.os.Build
import android.os.Bundle
import android.os.StatFs
import android.net.Uri
import android.content.Intent
import android.content.Context
import android.media.AudioManager
import androidx.core.content.FileProvider
import java.io.File
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    @Volatile private var pictureInPictureEligible = false
    @Volatile private var pictureInPictureGeneration: Long = -1L
    companion object {
        var channel: MethodChannel? = null
    }

    private val CHANNEL = "com.xamepage.app/call"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Allow activity to show on lock screen and wake device
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD
            )
        }
        requestOneTimePermissions()
        // CALLACCESS_PROMPT_V1: friendly, repeatable prompt, shown after the app has loaded
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            try { showCallAccessPromptIfNeeded() } catch (e: Exception) { e.printStackTrace() }
        }, 4000L)
        // EXACTALARM_PROMPT_V1: presence heartbeats need "Alarms & reminders" (off by default on Android 14+)
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            try { showExactAlarmPromptIfNeeded() } catch (e: Exception) { e.printStackTrace() }
        }, 9000L)
    }

    private fun showCallAccessPromptIfNeeded() {
        if (isFinishing || isDestroyed) return
        val act = intent?.action
        if (act == CallService.ACTION_ANSWER || act == CallService.ACTION_DECLINE ||
            act == CallService.ACTION_VIEW_INCOMING_CALL) return

        val prefs = getSharedPreferences("xamepage_prefs", MODE_PRIVATE)
        val needFsi = Build.VERSION.SDK_INT >= 34 &&
            !getSystemService(android.app.NotificationManager::class.java).canUseFullScreenIntent()
        val brand = Build.MANUFACTURER.lowercase()
        val isXiaomi = brand == "xiaomi" || brand == "redmi" || brand == "poco"

        val fsiCount = prefs.getInt("call_access_fsi_count", 0)
        val xmCount  = prefs.getInt("call_access_xiaomi_count", 0)
        val kind = when {
            needFsi && fsiCount < 4 -> "fsi"
            isXiaomi && xmCount < 3 -> "xiaomi"
            else -> return
        }
        val countKey = "call_access_${kind}_count"
        val lastKey  = "call_access_${kind}_last"
        val now = System.currentTimeMillis()
        if (now - prefs.getLong(lastKey, 0L) < 12L * 60L * 60L * 1000L) return
        prefs.edit()
            .putInt(countKey, prefs.getInt(countKey, 0) + 1)
            .putLong(lastKey, now)
            .apply()

        val message = if (kind == "fsi")
            "Allow XamePage to show incoming calls on your lock screen, so you never miss a call."
        else
            "On this phone, also switch on \"Show on lock screen\" and \"Display pop-up windows while running in the background\" for XamePage, so incoming calls appear when your phone is locked."

        android.app.AlertDialog.Builder(this)
            .setTitle("Don\'t miss a call")
            .setMessage(message)
            .setPositiveButton("Allow") { _, _ ->
                if (kind == "fsi") {
                    try {
                        startActivity(android.content.Intent(
                            "android.settings.MANAGE_APP_USE_FULL_SCREEN_INTENT",
                            Uri.parse("package:$packageName")
                        ))
                    } catch (_: Exception) { openCallAppDetails() }
                } else {
                    prefs.edit().putInt(countKey, 99).apply()
                    openXiaomiCallAccess()
                }
            }
            .setNegativeButton("Later", null)
            .show()
    }

    // EXACTALARM_PROMPT_V1: without exact alarms the presence heartbeat can slip past
    // the server's 7-minute window in Doze, so closed devices look offline.
    private fun showExactAlarmPromptIfNeeded() {
        if (isFinishing || isDestroyed) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val act = intent?.action
        if (act == CallService.ACTION_ANSWER || act == CallService.ACTION_DECLINE ||
            act == CallService.ACTION_VIEW_INCOMING_CALL) return
        val am = getSystemService(android.app.AlarmManager::class.java) ?: return
        if (am.canScheduleExactAlarms()) return

        val prefs = getSharedPreferences("xamepage_prefs", MODE_PRIVATE)
        val now = System.currentTimeMillis()
        if (now - prefs.getLong("call_access_fsi_last", 0L) < 60_000L ||
            now - prefs.getLong("call_access_xiaomi_last", 0L) < 60_000L) return
        val count = prefs.getInt("exact_alarm_prompt_count", 0)
        if (count >= 3) return
        if (now - prefs.getLong("exact_alarm_prompt_last", 0L) < 12L * 60L * 60L * 1000L) return
        prefs.edit()
            .putInt("exact_alarm_prompt_count", count + 1)
            .putLong("exact_alarm_prompt_last", now)
            .apply()

        android.app.AlertDialog.Builder(this)
            .setTitle("Stay reachable")
            .setMessage("Allow \"Alarms & reminders\" for XamePage, so your contacts can still find and call you when the app is closed.")
            .setPositiveButton("Allow") { _, _ ->
                try {
                    startActivity(android.content.Intent(
                        Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        Uri.parse("package:$packageName")
                    ))
                } catch (_: Exception) { openCallAppDetails() }
            }
            .setNegativeButton("Later", null)
            .show()
    }

    private fun openCallAppDetails() {
        try {
            startActivity(android.content.Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ))
        } catch (_: Exception) {}
    }

    private fun openXiaomiCallAccess() {
        val targets = listOf(
            "com.miui.permcenter.permissions.PermissionsEditorActivity",
            "com.miui.permcenter.permissions.AppPermissionsEditorActivity"
        )
        for (cls in targets) {
            try {
                startActivity(android.content.Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                    setClassName("com.miui.securitycenter", cls)
                    putExtra("extra_pkgname", packageName)
                })
                return
            } catch (_: Exception) {}
        }
        openCallAppDetails()
    }

    private fun requestOneTimePermissions() {
        val prefs = getSharedPreferences("xamepage_prefs", MODE_PRIVATE)
        val versionCode = packageManager.getPackageInfo(packageName, 0).versionCode
        if (prefs.getInt("permissions_asked_version", -1) == versionCode) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
            startActivity(android.content.Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = getSystemService(android.os.PowerManager::class.java)
            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                startActivity(android.content.Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName")))
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            androidx.core.app.ActivityCompat.requestPermissions(
                this,
                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                1001
            )
        }

            // CALLACCESS_PROMPT_V1: the full-screen-intent permission is no longer
            // opened from this one-time chain (it was buried under other prompts and
            // never asked again). showCallAccessPromptIfNeeded() handles it.
        prefs.edit().putInt("permissions_asked_version", versionCode).apply()

        // Cold start (app was fully killed): the Answer/Decline intent
        // arrives via getIntent() here, not onNewIntent, which is only
        // called when the Activity already exists. Handling it in both
        // places is what makes the notification's Answer button work on
        // the first tap regardless of whether the app was already running.
        // Wrapped defensively: this must never be able to crash a normal,
        // non-call app launch.
        try {
            handleCallIntent(intent)
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.xamepage.app/android_bridge")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setPictureInPictureEnabled" -> {
                        val generation = call.argument<Number>("generation")?.toLong()
                        if (generation != null && generation >= pictureInPictureGeneration) {
                            pictureInPictureGeneration = generation
                            pictureInPictureEligible =
                                call.argument<Boolean>("enabled") == true
                        }
                        result.success(true)
                    }
                        "isTv" -> {
                            val uiType = this@MainActivity.resources.configuration.uiMode and
                                android.content.res.Configuration.UI_MODE_TYPE_MASK
                            val pm = this@MainActivity.packageManager
                            result.success(
                                uiType == android.content.res.Configuration.UI_MODE_TYPE_TELEVISION ||
                                pm.hasSystemFeature("android.software.leanback") ||
                                pm.hasSystemFeature("amazon.hardware.fire_tv")
                            )
                        }
                    // XAMEPAGE_SHARE_RETURN_V1
                    "returnToPreviousApp" -> { // XAMEPAGE_SHARE_RETURN_V2
                        val ownWindow = this@MainActivity.isTaskRoot
                        result.success(true)
                        if (ownWindow) this@MainActivity.moveTaskToBack(true) else this@MainActivity.finish()
                    }
                    "startNativePresence" -> {
                        val token = call.argument<String>("token")
                        if (token.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            NativePresenceService.start(this@MainActivity, token)
                            result.success(true)
                        }
                    }
                    "stopNativePresence" -> {
                        NativePresenceService.stop(this@MainActivity)
                        result.success(true)
                    }
                    "getPresenceDiagnostics" -> {
                        val diagPrefs = getSharedPreferences("xamepage_native_presence", MODE_PRIVATE)
                        result.success(mapOf(
                            "started" to diagPrefs.getLong("diag_started", 0L),
                            "taskRemoved" to diagPrefs.getLong("diag_task_removed", 0L),
                            "destroyed" to diagPrefs.getLong("diag_destroyed", 0L),
                            "lastHeartbeat" to diagPrefs.getLong("diag_last_heartbeat", 0L),
                            "lastResponse" to diagPrefs.getInt("diag_last_response", 0),
                            "lastCallPushReceived" to diagPrefs.getLong("diag_last_call_push_received", 0L),
                            "lastCallNotifyPosted" to diagPrefs.getLong("diag_last_call_notify_posted", 0L),
                            "tokenStatus" to diagPrefs.getString("diag_token_status", "never"),
                            "tokenDetail" to diagPrefs.getString("diag_token_detail", ""),
                            "tokenTime" to diagPrefs.getLong("diag_token_time", 0L),
                            // EXACTALARM_DIAG_V1
                            "exactAlarms" to (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                                getSystemService(android.app.AlarmManager::class.java)?.canScheduleExactAlarms() == true)
                        ))
                    }
                    "writeTokenDiagnostic" -> {
                        val status = call.argument<String>("status") ?: "unknown"
                        val detail = call.argument<String>("detail") ?: ""
                        getSharedPreferences("xamepage_native_presence", MODE_PRIVATE)
                            .edit()
                            .putString("diag_token_status", status)
                            .putString("diag_token_detail", detail)
                            .putLong("diag_token_time", System.currentTimeMillis())
                            .apply()
                        result.success(true)
                    }
                    "openBatterySettings" -> {
                        var launched = false
                        // Try battery optimization settings first
                        try {
                            val i = android.content.Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                            i.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            launched = true
                        } catch (_: Exception) {}
                        // Fallback: app details settings
                        if (!launched) {
                            try {
                                val i = android.content.Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName"))
                                i.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(i)
                            } catch (_: Exception) {}
                        }
                        result.success(null)
                    }
                    "getDeviceBrand" -> result.success(android.os.Build.MANUFACTURER)
                    "getStorageInfo" -> {
                        try {
                            val stat = StatFs(android.os.Environment.getDataDirectory().path)
                            result.success(
                                mapOf(
                                    "availableBytes" to stat.availableBytes,
                                    "totalBytes" to stat.totalBytes
                                )
                            )
                        } catch (e: Exception) {
                            android.util.Log.e(
                                "XamePage",
                                "Storage information lookup failed",
                                e
                            )
                            result.error("STORAGE_INFO_FAILED", e.message, null)
                        }
                    }
                    "isBatteryOptimized" -> {
                        val pm = getSystemService(android.os.PowerManager::class.java)
                        result.success(!pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "saveMedia" -> {
                        val url      = call.argument<String>("url")      ?: ""
                        val fileName = call.argument<String>("fileName")  ?: "xamepage_file"
                        val mimeType = call.argument<String>("mimeType")  ?: "image/jpeg"
                        Thread {
                            val success = MediaSaverService.saveFromUrl(this, url, fileName, mimeType)
                            runOnUiThread { result.success(success) }
                        }.start()
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            val apkFile = File(path)
                            if (!apkFile.exists()) {
                                result.success(false)
                                return@setMethodCallHandler
                            }

                            val apkUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )

                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                val settingsIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                )
                                startActivity(settingsIntent)
                                result.success(false)
                                return@setMethodCallHandler
                            }

                            val installIntent = Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
                                setDataAndType(
                                    apkUri,
                                    "application/vnd.android.package-archive"
                                )
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                clipData = android.content.ClipData.newRawUri(
                                    "XamePage APK",
                                    apkUri
                                )
                            }

                            startActivity(installIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            android.util.Log.e(
                                "XamePage",
                                "APK installation failed for: $path",
                                e
                            )
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        val xameTelChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.xamepage.app/xametel"
        )
        XameTelVoiceManager.attachFlutterChannel(xameTelChannel)
        // XAMETEL_CONTEXT_V1: lets the manager place outgoing calls before any push arrives
        XameTelVoiceManager.setAppContext(applicationContext)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startCallService" -> {
                        val caller   = call.argument<String>("callerName") ?: "Unknown"
                        val callType = call.argument<String>("callType")   ?: "voice"
                        CallService.start(this, caller, callType, "", true)
                        result.success(null)
                    }
                    "prepareCallAudio" -> {
                        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        // Setting mode alone does not grant the app the audio
                        // hardware. Without requesting audio focus, a call can
                        // fully connect (ICE/tracks flowing) while staying
                        // silent both ways, especially on a cold-started
                        // Activity (wake-up call) where nothing else has
                        // granted this app focus yet. flutter_webrtc 0.12.5
                        // does not request focus itself, so it must happen
                        // here, before mode is set.
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val attrs = android.media.AudioAttributes.Builder()
                                .setUsage(android.media.AudioAttributes.USAGE_VOICE_COMMUNICATION)
                                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build()
                            val focusRequest = android.media.AudioFocusRequest.Builder(
                                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
                            )
                                .setAudioAttributes(attrs)
                                .setAcceptsDelayedFocusGain(false)
                                .build()
                            audioManager.requestAudioFocus(focusRequest)
                        } else {
                            @Suppress("DEPRECATION")
                            audioManager.requestAudioFocus(
                                null,
                                AudioManager.STREAM_VOICE_CALL,
                                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
                            )
                        }
                        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
                        audioManager.isMicrophoneMute = false
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                            @Suppress("DEPRECATION")
                            audioManager.isSpeakerphoneOn = false
                        }
                        result.success(null)
                    }
                    "stopCallService" -> {
                        CallService.stop(this)
                        result.success(null)
                    }
                    "dismissIncomingCall" -> {
                        val mgr = getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager
                        mgr.cancel(CallService.NOTIF_ID + 1)
                        CallService.stop(this)
                        result.success(null)
                    }
                    "callConnected" -> {
                        // Called from Dart once onConnectionState reports the
                        // call is genuinely connected. Safe to release the
                        // foreground service/wake lock now — WebRTC setup is
                        // done, so we no longer need to guard against the OS
                        // throttling background network mid-negotiation.
                        CallService.stop(this)
                        result.success(null)
                    }
                    "keepScreenOn" -> {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    "releaseScreen" -> {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleCallIntent(intent: android.content.Intent?) {
        // CALLSVC_A14_V1: the user acted on the call (or the call screen is visible),
        // so the app is now eligible to add the microphone foreground-service type.
        if (intent?.action == CallService.ACTION_ANSWER ||
            intent?.action == CallService.ACTION_VIEW_INCOMING_CALL) {
            CallService.upgradeToMicrophone(this)
        }
        // XAMETEL_RING_V1: XameTel calls go to the XameTel screen and Twilio, not the messenger call flow
        val xtCid = intent?.getStringExtra("caller_id") ?: ""
        if (xtCid.startsWith("xametel:")) {
            val xtSid = xtCid.removePrefix("xametel:")
            when (intent?.action) {
                CallService.ACTION_DECLINE -> {
                    CallService.stop(this)
                    (getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager).cancel(CallService.NOTIF_ID + 1)
                    XameTelVoiceManager.declineFromNotification(xtSid)
                }
                CallService.ACTION_ANSWER -> { // XAMETEL_ANSWER_NOTIF_V1: Answer accepts straight away
                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ XameTelVoiceManager.reshowIncoming(xtSid, true) }, 1200L)
                }
                CallService.ACTION_VIEW_INCOMING_CALL -> {
                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ XameTelVoiceManager.reshowIncoming(xtSid, false) }, 1200L)
                }
            }
            return
        }
        val engine = flutterEngine ?: return
        when (intent?.action) {
            CallService.ACTION_ANSWER -> {
                // Do NOT stop CallService here. Stopping it immediately drops
                // the foreground-service status and releases the wake lock
                // before joinCall()'s WebRTC setup (getUserMedia, SDP
                // negotiation, ICE) has even started — a window that can
                // take several seconds. On newer Android versions, losing
                // foreground status mid-negotiation can get the process's
                // background network throttled, causing ICE to never
                // connect or to connect briefly then die. CallService is now
                // stopped from Dart via the "callConnected" bridge call,
                // once the call has actually connected — see onConnectionState.
                val mgr = getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager
                mgr.cancel(CallService.NOTIF_ID + 1)
                val callerId   = intent.getStringExtra("caller_id")   ?: ""
                val callerName = intent.getStringExtra("caller_name") ?: ""
                val callType   = intent.getStringExtra("call_type")   ?: "voice"
                MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                    .invokeMethod("navigateToIncomingCall", mapOf(
                        "callerId"   to callerId,
                        "callerName" to callerName,
                        "callType"   to callType
                    ))
            }
            CallService.ACTION_DECLINE -> {
                CallService.stop(this)
                val mgr = getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager
                mgr.cancel(CallService.NOTIF_ID + 1)
                MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                    .invokeMethod("onCallDeclined", null)
            }
            CallService.ACTION_VIEW_INCOMING_CALL -> {
                // Tapped the notification body (not the Answer button).
                // Show the incoming call screen and start the ringtone
                // immediately, but don't dismiss the notification or stop
                // CallService yet — the call hasn't actually been answered,
                // just viewed. Answering is still decided from within the
                // incoming call screen itself.
                val callerId   = intent.getStringExtra("caller_id")   ?: ""
                val callerName = intent.getStringExtra("caller_name") ?: ""
                val callType   = intent.getStringExtra("call_type")   ?: "voice"
                MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                    .invokeMethod("navigateToIncomingCall", mapOf(
                        "callerId"   to callerId,
                        "callerName" to callerName,
                        "callType"   to callType
                    ))
            }
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pictureInPictureEligible && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                val params = android.app.PictureInPictureParams.Builder()
                    .setAspectRatio(android.util.Rational(9, 16))
                    .build()
                enterPictureInPictureMode(params)
            } catch (_: Exception) {
                pictureInPictureEligible = false
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        try {
            handleCallIntent(intent)
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    override fun onDestroy() {
        super.onDestroy()
    }
}
