package de.schritt.schritt

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.lifecycle.Lifecycle
import de.schritt.schritt.cook.CookBridge
import de.schritt.schritt.jam.JamBridge
import de.schritt.schritt.wake.Guard
import de.schritt.schritt.wake.Offer
import de.schritt.schritt.wake.RingActivity
import de.schritt.schritt.wake.RingService
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkBridge
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.time.YearMonth

// nach dem Beenden durch Android kommt der alte Intent wieder, der Tipp auf die Meldung ist da schon verbraucht
internal fun launchAction(action: String?, rebuilt: Boolean) =
    if (rebuilt && action == "SELECT_NOTIFICATION") Intent.ACTION_MAIN else action

// lief der Klingel-Bildschirm zuerst, hat Flutters Behälter eine andere Nummer und der alte Bildschirm bliebe weiß
private fun withoutScreen(state: Bundle?): Bundle? {
    val parts = state?.getBundle("androidx.lifecycle.BundlableSavedStateRegistry.key") ?: return null
    // der Rest muss bleiben, sonst kommen Lieder aus der offenen Dateiauswahl nicht mehr an
    if (!parts.containsKey("android:support:fragments")) return null
    parts.remove("android:support:fragments")
    return state
}

// local_auth braucht eine FragmentActivity für den Fingerabdruck-Dialog
class MainActivity : FlutterFragmentActivity() {
    companion object {
        var front = false
            private set
    }

    private val ring = Offer()
    private val tones = TonePicker(this)
    private val backups = BackupPicker(this)
    private val health = Health(this)
    private val daily = DailyHealth(this)
    private val photos = PhotoPick(this)
    private val walks = WalkBridge(this)
    private val samsung = SamsungPicker(this)
    private val dictation = Dictation(this)

    override fun onCreate(savedInstanceState: Bundle?) {
        intent.action = launchAction(intent.action, rebuilt = savedInstanceState != null)
        super.onCreate(withoutScreen(savedInstanceState))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "schritt/system").setMethodCallHandler { call, result ->
            when (call.method) {
                "ignoresBattery" ->
                    result.success(getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName))
                "requestBattery" -> {
                    startActivity(
                        Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
                    )
                    result.success(null)
                }
                "openNotificationSettings" -> {
                    startActivity(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    )
                    result.success(null)
                }
                "hideInRecents" -> {
                    // ohne Vorschaubild zeigt „Zuletzt verwendet“ bei aktiver Sperre keine Aufgaben, Screenshots bleiben erlaubt
                    if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(call.arguments != true)
                    result.success(null)
                }
                "canFullScreen" ->
                    result.success(
                        Build.VERSION.SDK_INT < 34 || getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
                    )
                "openFullScreenSettings" -> {
                    startActivity(
                        if (Build.VERSION.SDK_INT >= 34) {
                            Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName"))
                        } else {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                    )
                    result.success(null)
                }
                "canOverlay" -> result.success(Settings.canDrawOverlays(this))
                "openOverlaySettings" -> {
                    // ab Android 11 übergeht Android das Paket und zeigt die Liste aller Apps
                    startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                "alarmsThroughDnd" -> result.success(alarmsThroughDnd(this))
                "lockscreenNotifications" -> result.success(lockscreenNotifications())
                "cameraAllowed" ->
                    result.success(checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
                "openAppSettings" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                "openJellyfin" -> {
                    val start = packageManager.getLaunchIntentForPackage("org.jellyfin.mobile")
                    if (start != null) startActivity(start)
                    result.success(start != null)
                }
                "relaunch" -> {
                    // ohne Pause bis exit: auch der Wecker kommt auf dem Hauptthread an, dazwischen kann keiner anfangen
                    // aus dem Hintergrund ließe Android den Neustart nicht zu, dann bliebe Kriegich zu und kein Wecker gestellt
                    if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) || WakePlan.soon(this)) {
                        return@setMethodCallHandler result.success(false)
                    }
                    startActivity(Intent.makeRestartActivityTask(ComponentName(this, MainActivity::class.java)))
                    Runtime.getRuntime().exit(0)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "schritt/wake").setMethodCallHandler { call, result ->
            when (call.method) {
                "arm" -> {
                    val slots = call.arguments as List<*>
                    WakePlan.replace(this, slots.map { WakePlan.readSlot(it as Map<*, *>) })
                    result.success(null)
                }
                "readLog" -> {
                    WakePlan.cleanup(this)
                    result.success(WakePlan.log(this))
                }
                "ackLog" -> {
                    WakePlan.ack(this, (call.arguments as List<*>).map { it as String })
                    result.success(null)
                }
                "emergencyLeft" ->
                    result.success(mapOf("left" to WakePlan.emergencyLeft(this), "month" to YearMonth.now().monthValue))
                "locked" -> {
                    val now = System.currentTimeMillis()
                    result.success(
                        (WakePlan.held(this, now) + Guard.locked(WakePlan.slots(this), now)).map {
                            mapOf(
                                "alarmId" to it.alarmId,
                                "targetId" to it.targetId,
                                "atMs" to it.atMs,
                                "nextMs" to Guard.nextMs(it, now),
                                "lastMs" to it.lastMs,
                            )
                        }
                    )
                }
                "dropped" ->
                    result.success(
                        WakePlan.dropped(this, System.currentTimeMillis()).map { mapOf("alarmId" to it.alarmId, "atMs" to it.atMs) }
                    )
                "near" -> {
                    val now = System.currentTimeMillis()
                    val slots = { near: List<WakePlan.Slot> ->
                        near.map { mapOf("alarmId" to it.alarmId, "atMs" to it.atMs, "lastMs" to it.lastMs) }
                    }
                    result.success(
                        mapOf("rings" to slots(Guard.near(WakePlan.slots(this), now)), "off" to slots(WakePlan.off(this, now)))
                    )
                }
                "turnOff" ->
                    result.success(WakePlan.turnOff(this, call.argument<Number>("atMs")!!.toLong(), call.argument("alarmId")!!) != null)
                "turnOn" ->
                    result.success(WakePlan.turnOn(this, call.argument<Number>("atMs")!!.toLong(), call.argument("alarmId")!!))
                "release" -> {
                    WakePlan.release(this, call.arguments as String?)
                    result.success(null)
                }
                "soon" -> result.success(mapOf("soon" to WakePlan.soon(this), "planned" to WakePlan.planned(this)))
                "nextRing" -> {
                    val slots = call.arguments as List<*>
                    result.success(WakePlan.upcoming(this, slots.map { WakePlan.readSlot(it as Map<*, *>) }))
                }
                else -> tones.answer(call, result)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "schritt/screen").setMethodCallHandler { call, result ->
            when (call.method) {
                "keepOn" -> {
                    val keep = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (call.arguments == true) window.addFlags(keep) else window.clearFlags(keep)
                    result.success(null)
                }
                "secure" -> {
                    val hide = WindowManager.LayoutParams.FLAG_SECURE
                    if (call.arguments == true) window.addFlags(hide) else window.clearFlags(hide)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        Update.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        Passwords.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        PdfPages.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        ShareActivity.attach(flutterEngine.dartExecutor.binaryMessenger)
        backups.attach(flutterEngine.dartExecutor.binaryMessenger)
        health.attach(flutterEngine.dartExecutor.binaryMessenger)
        daily.attach(flutterEngine.dartExecutor.binaryMessenger)
        WorkBridge.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        BathMusic.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        photos.attach(flutterEngine.dartExecutor.binaryMessenger)
        CutOut.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        walks.attach(flutterEngine.dartExecutor.binaryMessenger)
        JamBridge.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        CookBridge.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        samsung.attach(flutterEngine.dartExecutor.binaryMessenger)
        dictation.attach(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        Update.detach(this)
        walks.detach()
        CutOut.detach()
        Dictation.stop()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        Update.resumed(this)
        front = true
        RingService.current?.takeIf { it.loud && !RingActivity.shown && ring.take() }?.show()
    }

    override fun onPause() {
        front = false
        Dictation.stop()
        Update.paused()
        super.onPause()
    }

    override fun onStop() {
        BathMusic.stop()
        TonePreview.stop()
        ring.left(RingActivity.shown)
        super.onStop()
    }

    // kein öffentlicher Schlüssel, ab Android 12 kann das Lesen verboten sein
    private fun lockscreenNotifications(): Boolean? =
        try {
            Settings.Secure.getInt(contentResolver, "lock_screen_show_notifications", -1).takeIf { it >= 0 }?.let { it != 0 }
        } catch (e: SecurityException) {
            null
        }
}

fun alarmsThroughDnd(context: Context): Boolean? {
    val nm = context.getSystemService(NotificationManager::class.java)
    return when (nm.currentInterruptionFilter) {
        NotificationManager.INTERRUPTION_FILTER_ALL, NotificationManager.INTERRUPTION_FILTER_ALARMS -> true
        NotificationManager.INTERRUPTION_FILTER_NONE -> false
        NotificationManager.INTERRUPTION_FILTER_PRIORITY ->
            try {
                (nm.notificationPolicy.priorityCategories and NotificationManager.Policy.PRIORITY_CATEGORY_ALARMS) != 0
            } catch (e: SecurityException) {
                null
            }
        else -> null
    }
}
