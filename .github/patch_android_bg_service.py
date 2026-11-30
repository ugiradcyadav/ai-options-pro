import glob
import os
import re

kt_files = glob.glob("android/app/src/main/kotlin/**/MainActivity.kt", recursive=True)
assert kt_files, "MainActivity.kt not found"
main_kt = kt_files[0]
pkg_dir = os.path.dirname(main_kt)

with open(main_kt, "r") as f:
    orig = f.read()

m = re.search(r"^package\s+([^\s]+)", orig, re.MULTILINE)
assert m, "Package declaration not found in MainActivity.kt"
pkg = m.group(1)

service_kt = f"""package {pkg}

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

class LiveFeedForegroundService : Service() {{
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {{
        val title = intent?.getStringExtra("title") ?: "Sadhu AI • Live Feed Active"
        createChannel()
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText("WebSocket live quotes, 1m candle deltas & SL monitor active")
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(pendingIntent)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {{
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        }} else {{
            startForeground(NOTIFICATION_ID, notification)
        }}

        try {{
            if (wakeLock == null) {{
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "SadhuAI::LiveFeedLock")
                wakeLock?.setReferenceCounted(false)
            }}
            if (wakeLock?.isHeld == false) {{
                wakeLock?.acquire(10 * 60 * 60 * 1000L)
            }}
        }} catch (_: Exception) {{
        }}

        return START_STICKY
    }}

    override fun onDestroy() {{
        try {{
            if (wakeLock?.isHeld == true) wakeLock?.release()
        }} catch (_: Exception) {{
        }}
        wakeLock = null
        super.onDestroy()
    }}

    private fun createChannel() {{
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {{
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Sadhu AI Live Market Feed",
                NotificationManager.IMPORTANCE_LOW
            ).apply {{
                description = "Keeps live WebSocket quotes and Trailing SL active when minimized"
                setShowBadge(false)
            }}
            val manager = getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(channel)
        }}
    }}

    companion object {{
        const val CHANNEL_ID = "sadhu_live_feed_channel"
        const val NOTIFICATION_ID = 4109
    }}
}}
"""

with open(os.path.join(pkg_dir, "LiveFeedForegroundService.kt"), "w") as f:
    f.write(service_kt)

new_main_kt = f"""package {pkg}

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {{
    private val channelName = "com.sadhuai.trading/bg_feed"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler {{ call, result ->
                when (call.method) {{
                    "start" -> {{
                        try {{
                            val title = call.argument<String>("title") ?: "Sadhu AI • Live Feed Active"
                            val intent = Intent(this, LiveFeedForegroundService::class.java)
                            intent.putExtra("title", title)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {{
                                startForegroundService(intent)
                            }} else {{
                                startService(intent)
                            }}
                            result.success(true)
                        }} catch (e: Exception) {{
                            result.error("BG_START_ERR", e.message, null)
                        }}
                    }}
                    "stop" -> {{
                        try {{
                            stopService(Intent(this, LiveFeedForegroundService::class.java))
                            result.success(true)
                        }} catch (e: Exception) {{
                            result.error("BG_STOP_ERR", e.message, null)
                        }}
                    }}
                    else -> result.notImplemented()
                }}
            }}
    }}
}}
"""

with open(main_kt, "w") as f:
    f.write(new_main_kt)

manifest_path = "android/app/src/main/AndroidManifest.xml"
with open(manifest_path, "r") as f:
    manifest = f.read()

perms = [
    "android.permission.INTERNET",
    "android.permission.USE_BIOMETRIC",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
    "android.permission.WAKE_LOCK",
    "android.permission.POST_NOTIFICATIONS",
]
for perm in perms:
    if perm not in manifest:
        manifest = manifest.replace(
            "<application",
            f'    <uses-permission android:name="{perm}"/>\n    <application',
            1,
        )

if 'android:allowBackup="true"' in manifest:
    manifest = manifest.replace('android:allowBackup="true"', 'android:allowBackup="false"')
elif "android:allowBackup=" not in manifest:
    manifest = manifest.replace(
        "<application",
        '<application android:allowBackup="false" android:fullBackupContent="false"',
        1,
    )

manifest = re.sub(r'android:label="[^"]*"', 'android:label="Sadhu AI"', manifest, count=1)

service_tag = (
    '        <service\n'
    '            android:name=".LiveFeedForegroundService"\n'
    '            android:exported="false"\n'
    '            android:foregroundServiceType="dataSync"/>\n'
)
if "LiveFeedForegroundService" not in manifest:
    manifest = manifest.replace("</application>", service_tag + "    </application>", 1)

with open(manifest_path, "w") as f:
    f.write(manifest)

print("Patched MainActivity.kt, LiveFeedForegroundService.kt, and AndroidManifest.xml cleanly.")
