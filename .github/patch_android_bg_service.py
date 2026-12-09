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

SERVICE_TEMPLATE = """package __PKG__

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

class LiveFeedForegroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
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

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }

        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "SadhuAI::LiveFeedLock")
                wakeLock?.setReferenceCounted(false)
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(10 * 60 * 60 * 1000L)
            }
        } catch (_: Exception) {
        }

        return START_STICKY
    }

    override fun onDestroy() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
        super.onDestroy()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Sadhu AI Live Market Feed",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps live WebSocket quotes and Trailing SL active when minimized"
                setShowBadge(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(channel)
        }
    }

    companion object {
        const val CHANNEL_ID = "sadhu_live_feed_channel"
        const val NOTIFICATION_ID = 4109
    }
}
"""

KRONOS_TEMPLATE = """package __PKG__

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.sqrt

class KronosMiniNativeRunner(private val context: Context) {
    private val executor = Executors.newSingleThreadExecutor()
    private var env: OrtEnvironment? = null
    private var session: OrtSession? = null
    private var metaJson: String = ""

    @Synchronized
    private fun ensureSession(): OrtSession? {
        if (session != null) return session
        return try {
            val assetList = context.assets.list("models")?.toList() ?: emptyList()
            if (!assetList.contains("kronos_mini_fp32.onnx")) return null
            if (assetList.contains("kronos_mini_meta.json")) {
                metaJson = context.assets.open("models/kronos_mini_meta.json")
                    .bufferedReader().use { it.readText() }
            }
            val outFile = File(context.filesDir, "kronos_mini_fp32.onnx")
            if (!outFile.exists() || outFile.length() == 0L) {
                context.assets.open("models/kronos_mini_fp32.onnx").use { input ->
                    FileOutputStream(outFile).use { output ->
                        input.copyTo(output)
                    }
                }
            }
            val e = OrtEnvironment.getEnvironment()
            val opts = OrtSession.SessionOptions()
            opts.setIntraOpNumThreads(2)
            env = e
            session = e.createSession(outFile.absolutePath, opts)
            session
        } catch (_: Exception) {
            null
        }
    }

    fun getInfo(callback: (Map<String, Any>) -> Unit) {
        executor.execute {
            val s = ensureSession()
            callback(
                mapOf(
                    "bundled" to (s != null),
                    "precision" to "FP32",
                    "meta" to metaJson
                )
            )
        }
    }

    fun predictNextBar(
        ohlcvFlat: List<Double>,
        stampsFlat: List<Int>,
        seqLen: Int,
        callback: (Map<String, Any>?) -> Unit
    ) {
        executor.execute {
            try {
                val s = ensureSession()
                val e = env
                if (s == null || e == null || seqLen < 4 || ohlcvFlat.size < seqLen * 6 || stampsFlat.size < seqLen * 5) {
                    callback(null)
                    return@execute
                }

                val means = DoubleArray(6)
                val stds = DoubleArray(6)
                for (c in 0 until 6) {
                    var sum = 0.0
                    for (t in 0 until seqLen) sum += ohlcvFlat[t * 6 + c]
                    val mean = sum / seqLen.toDouble()
                    means[c] = mean
                    var sq = 0.0
                    for (t in 0 until seqLen) {
                        val d = ohlcvFlat[t * 6 + c] - mean
                        sq += d * d
                    }
                    stds[c] = max(1e-5, sqrt(sq / seqLen.toDouble()))
                }

                val normFloat = FloatArray(seqLen * 6)
                for (t in 0 until seqLen) {
                    for (c in 0 until 6) {
                        val v = (ohlcvFlat[t * 6 + c] - means[c]) / stds[c]
                        normFloat[t * 6 + c] = v.coerceIn(-8.0, 8.0).toFloat()
                    }
                }

                val stampLong = LongArray(seqLen * 5)
                for (i in 0 until seqLen * 5) {
                    stampLong[i] = stampsFlat[i].toLong()
                }

                val ohlcvTensor = OnnxTensor.createTensor(
                    e,
                    FloatBuffer.wrap(normFloat),
                    longArrayOf(1L, seqLen.toLong(), 6L)
                )
                val stampTensor = OnnxTensor.createTensor(
                    e,
                    LongBuffer.wrap(stampLong),
                    longArrayOf(1L, seqLen.toLong(), 5L)
                )

                ohlcvTensor.use { ot ->
                    stampTensor.use { st ->
                        val outputs = s.run(mapOf("ohlcv" to ot, "stamps" to st))
                        outputs.use { res ->
                            val rawOut = res[0].value
                            val predRow: FloatArray? = when (rawOut) {
                                is Array<*> -> {
                                    val firstBatch = rawOut.firstOrNull()
                                    when (firstBatch) {
                                        is Array<*> -> firstBatch.lastOrNull() as? FloatArray
                                        is FloatArray -> firstBatch
                                        else -> null
                                    }
                                }
                                else -> null
                            }
                            if (predRow == null || predRow.size < 4) {
                                callback(null)
                                return@execute
                            }
                            val predOpen = predRow[0].toDouble() * stds[0] + means[0]
                            val predHigh = predRow[1].toDouble() * stds[1] + means[1]
                            val predLow = predRow[2].toDouble() * stds[2] + means[2]
                            val predClose = predRow[3].toDouble() * stds[3] + means[3]
                            callback(
                                mapOf(
                                    "open" to predOpen,
                                    "high" to predHigh,
                                    "low" to predLow,
                                    "close" to predClose,
                                    "precision" to "FP32"
                                )
                            )
                        }
                    }
                }
            } catch (_: Exception) {
                callback(null)
            }
        }
    }
}
"""

ALERT_SOUND_TEMPLATE = """package __PKG__

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import java.io.File

class AlertSoundNativePlayer(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var mediaPlayer: MediaPlayer? = null
    private var toneGenerator: ToneGenerator? = null
    private var stopRunnable: Runnable? = null
    private var prevAlarmVolume: Int? = null

    @Synchronized
    fun stop() {
        stopRunnable?.let { mainHandler.removeCallbacks(it) }
        stopRunnable = null
        try {
            mediaPlayer?.let { mp ->
                if (mp.isPlaying) mp.stop()
                mp.reset()
                mp.release()
            }
        } catch (_: Exception) {
        }
        mediaPlayer = null

        try {
            toneGenerator?.stopTone()
            toneGenerator?.release()
        } catch (_: Exception) {
        }
        toneGenerator = null

        restoreAlarmVolume()
    }

    private fun ensureAudibleAlarmVolumeIfNeeded(bypassSilent: Boolean) {
        if (!bypassSilent) return
        try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            val cur = am.getStreamVolume(AudioManager.STREAM_ALARM)
            val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            val minTarget = (maxVol * 0.70).toInt().coerceAtLeast(1)
            if (cur < minTarget) {
                prevAlarmVolume = cur
                am.setStreamVolume(AudioManager.STREAM_ALARM, minTarget, 0)
            }
        } catch (_: Exception) {
            prevAlarmVolume = null
        }
    }

    private fun restoreAlarmVolume() {
        val saved = prevAlarmVolume ?: return
        prevAlarmVolume = null
        try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            am.setStreamVolume(AudioManager.STREAM_ALARM, saved, 0)
        } catch (_: Exception) {
        }
    }

    private fun vibratePattern(slot: String) {
        try {
            val pattern = when (slot) {
                "buy_ce" -> longArrayOf(0, 180, 90, 260)
                "buy_pe" -> longArrayOf(0, 280, 90, 160, 90, 280)
                "pre_spike" -> longArrayOf(0, 110, 70, 110, 70, 220)
                else -> longArrayOf(0, 200, 100, 200)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator?.vibrate(VibrationEffect.createWaveform(pattern, -1))
            } else {
                @Suppress("DEPRECATION")
                val vib = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    vib?.vibrate(VibrationEffect.createWaveform(pattern, -1))
                } else {
                    @Suppress("DEPRECATION")
                    vib?.vibrate(pattern, -1)
                }
            }
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun playAlert(
        slot: String,
        filePath: String?,
        bypassSilent: Boolean,
        vibrate: Boolean,
        maxDurationMs: Long
    ): Map<String, Any> {
        stop()
        val safeMaxMs = maxDurationMs.coerceIn(1500L, 8000L)
        if (vibrate) vibratePattern(slot)
        ensureAudibleAlarmVolumeIfNeeded(bypassSilent)

        val f = if (!filePath.isNullOrBlank()) File(filePath) else null
        if (f != null && f.exists() && f.length() > 128L) {
            return try {
                val usage = if (bypassSilent) {
                    AudioAttributes.USAGE_ALARM
                } else {
                    AudioAttributes.USAGE_NOTIFICATION_EVENT
                }
                val attrs = AudioAttributes.Builder()
                    .setUsage(usage)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val mp = MediaPlayer()
                mp.setAudioAttributes(attrs)
                mp.setDataSource(f.absolutePath)
                mp.setOnCompletionListener {
                    mainHandler.post { stop() }
                }
                mp.setOnErrorListener { _, _, _ ->
                    mainHandler.post { stop() }
                    true
                }
                mp.prepare()
                mp.start()
                mediaPlayer = mp

                val cutTask = Runnable { stop() }
                stopRunnable = cutTask
                mainHandler.postDelayed(cutTask, safeMaxMs)
                mapOf("ok" to true, "mode" to "CUSTOM_MP3", "maxMs" to safeMaxMs)
            } catch (e: Exception) {
                playFallbackTone(slot, bypassSilent, safeMaxMs.coerceAtMost(2400L))
                mapOf("ok" to true, "mode" to "FALLBACK_TONE", "note" to (e.message ?: "MP3 decode error"))
            }
        }

        playFallbackTone(slot, bypassSilent, safeMaxMs.coerceAtMost(2200L))
        return mapOf("ok" to true, "mode" to "BUILTIN_TONE")
    }

    private fun playFallbackTone(slot: String, bypassSilent: Boolean, durationMs: Long) {
        try {
            val stream = if (bypassSilent) AudioManager.STREAM_ALARM else AudioManager.STREAM_NOTIFICATION
            val tone = when (slot) {
                "buy_ce" -> ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD
                "buy_pe" -> ToneGenerator.TONE_CDMA_ABBR_ALERT
                "pre_spike" -> ToneGenerator.TONE_CDMA_PIP
                else -> ToneGenerator.TONE_PROP_BEEP2
            }
            val tg = ToneGenerator(stream, 95)
            toneGenerator = tg
            tg.startTone(tone, durationMs.toInt())
            val cutTask = Runnable { stop() }
            stopRunnable = cutTask
            mainHandler.postDelayed(cutTask, durationMs + 150L)
        } catch (_: Exception) {
            restoreAlarmVolume()
        }
    }
}
"""

MAIN_TEMPLATE = """package __PKG__

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private val bgChannelName = "com.sadhuai.trading/bg_feed"
    private val kronosChannelName = "com.sadhuai.trading/kronos_mini"
    private val vaultChannelName = "com.sadhuai.trading/vault_io"
    private val soundChannelName = "com.sadhuai.trading/alert_sound"
    private val reqPickVault = 4192
    private val reqPickAudio = 4193

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var kronosRunner: KronosMiniNativeRunner? = null
    private var soundPlayer: AlertSoundNativePlayer? = null
    private var pendingVaultPickResult: MethodChannel.Result? = null
    private var pendingAudioPickResult: MethodChannel.Result? = null
    private var pendingAudioSlot: String = "buy_ce"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        kronosRunner = KronosMiniNativeRunner(applicationContext)
        soundPlayer = AlertSoundNativePlayer(applicationContext)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, bgChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        try {
                            val title = call.argument<String>("title") ?: "Sadhu AI • Live Feed Active"
                            val intent = Intent(this, LiveFeedForegroundService::class.java)
                            intent.putExtra("title", title)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("BG_START_ERR", e.message, null)
                        }
                    }
                    "stop" -> {
                        try {
                            stopService(Intent(this, LiveFeedForegroundService::class.java))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("BG_STOP_ERR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, kronosChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "info" -> {
                        kronosRunner?.getInfo { info ->
                            runOnUiThread { result.success(info) }
                        } ?: result.success(mapOf("bundled" to false))
                    }
                    "predict" -> {
                        val ohlcv = call.argument<List<Double>>("ohlcv") ?: emptyList()
                        val stamps = call.argument<List<Int>>("stamps") ?: emptyList()
                        val seqLen = call.argument<Int>("seqLen") ?: 0
                        kronosRunner?.predictNextBar(ohlcv, stamps, seqLen) { pred ->
                            runOnUiThread { result.success(pred) }
                        } ?: result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, vaultChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToDownloads" -> {
                        val srcPath = call.argument<String>("srcPath") ?: ""
                        val fileName = call.argument<String>("fileName") ?: "sadhu_vault.sadhuvault.gz"
                        ioExecutor.execute {
                            val out = saveFileToDownloads(srcPath, fileName)
                            runOnUiThread { result.success(out) }
                        }
                    }
                    "pickVaultFile" -> {
                        if (pendingVaultPickResult != null) {
                            result.success(mapOf("ok" to false, "error" to "File picker already active"))
                            return@setMethodCallHandler
                        }
                        pendingVaultPickResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqPickVault)
                        } catch (e: Exception) {
                            pendingVaultPickResult = null
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "Picker launch failed")))
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, soundChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "play" -> {
                        val slot = call.argument<String>("slot") ?: "buy_ce"
                        val filePath = call.argument<String>("filePath")
                        val bypassSilent = call.argument<Boolean>("bypassSilent") ?: true
                        val vibrate = call.argument<Boolean>("vibrate") ?: true
                        val maxDurationMs = (call.argument<Number>("maxDurationMs")?.toLong()) ?: 8000L
                        val out = soundPlayer?.playAlert(slot, filePath, bypassSilent, vibrate, maxDurationMs)
                            ?: mapOf("ok" to false, "error" to "Player uninitialized")
                        result.success(out)
                    }
                    "stop" -> {
                        soundPlayer?.stop()
                        result.success(true)
                    }
                    "deleteSlotFile" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        try {
                            if (filePath.isNotEmpty()) {
                                val f = File(filePath)
                                if (f.exists()) f.delete()
                            }
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "pickAudioFile" -> {
                        if (pendingAudioPickResult != null) {
                            result.success(mapOf("ok" to false, "error" to "Audio picker already active"))
                            return@setMethodCallHandler
                        }
                        pendingAudioSlot = (call.argument<String>("slot") ?: "buy_ce")
                            .replace(Regex("[^a-zA-Z0-9_]"), "")
                        pendingAudioPickResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "audio/*"
                                putExtra(
                                    Intent.EXTRA_MIME_TYPES,
                                    arrayOf("audio/mpeg", "audio/mp3", "audio/wav", "audio/ogg", "audio/*")
                                )
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqPickAudio)
                        } catch (e: Exception) {
                            pendingAudioPickResult = null
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "Audio picker launch failed")))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        soundPlayer?.stop()
        super.onDestroy()
    }

    private fun saveFileToDownloads(srcPath: String, fileName: String): Map<String, Any> {
        return try {
            val src = File(srcPath)
            if (!src.exists() || src.length() == 0L) {
                return mapOf("ok" to false, "error" to "Source vault file missing")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                    put(
                        MediaStore.Downloads.RELATIVE_PATH,
                        Environment.DIRECTORY_DOWNLOADS + "/SadhuAI_Backup"
                    )
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = applicationContext.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return mapOf("ok" to false, "error" to "MediaStore insert failed")
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { input -> input.copyTo(out) }
                } ?: return mapOf("ok" to false, "error" to "Cannot open Downloads output stream")
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                mapOf(
                    "ok" to true,
                    "location" to "Downloads/SadhuAI_Backup/$fileName",
                    "uri" to uri.toString()
                )
            } else {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    "SadhuAI_Backup"
                )
                if (!dir.exists()) dir.mkdirs()
                val dst = File(dir, fileName)
                FileInputStream(src).use { input ->
                    FileOutputStream(dst).use { out -> input.copyTo(out) }
                }
                mapOf(
                    "ok" to true,
                    "location" to dst.absolutePath
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "Export failed"))
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode == reqPickAudio) {
            val cb = pendingAudioPickResult ?: return
            pendingAudioPickResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb.success(mapOf("ok" to false, "cancelled" to true))
                return
            }
            val uri = data.data!!
            val slot = pendingAudioSlot
            ioExecutor.execute {
                try {
                    var displayName = "${slot}_alert.mp3"
                    contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameIdx >= 0 && cursor.moveToFirst()) {
                            displayName = cursor.getString(nameIdx) ?: displayName
                        }
                    }
                    val dir = File(filesDir, "sadhu_alert_sounds")
                    if (!dir.exists()) dir.mkdirs()
                    val dst = File(dir, "slot_${slot}.mp3")
                    contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(dst).use { output -> input.copyTo(output) }
                    } ?: run {
                        runOnUiThread {
                            cb.success(mapOf("ok" to false, "error" to "Cannot read selected audio file"))
                        }
                        return@execute
                    }
                    if (dst.length() > 5L * 1024L * 1024L) {
                        dst.delete()
                        runOnUiThread {
                            cb.success(mapOf("ok" to false, "error" to "Audio file too large (>5 MB). Pick a 4-8s MP3 clip."))
                        }
                        return@execute
                    }
                    var durationMs = 0L
                    try {
                        val mmr = MediaMetadataRetriever()
                        mmr.setDataSource(dst.absolutePath)
                        durationMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                        mmr.release()
                    } catch (_: Exception) {
                    }
                    runOnUiThread {
                        cb.success(
                            mapOf(
                                "ok" to true,
                                "path" to dst.absolutePath,
                                "name" to displayName,
                                "durationMs" to durationMs
                            )
                        )
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        cb.success(mapOf("ok" to false, "error" to (e.message ?: "Audio import failed")))
                    }
                }
            }
            return
        }

        if (requestCode != reqPickVault) return
        val cb = pendingVaultPickResult ?: return
        pendingVaultPickResult = null

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            cb.success(mapOf("ok" to false, "cancelled" to true))
            return
        }
        val uri = data.data!!
        ioExecutor.execute {
            try {
                var displayName = "vault_backup"
                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && cursor.moveToFirst()) {
                        displayName = cursor.getString(nameIdx) ?: displayName
                    }
                }
                val tmpOut = File(cacheDir, "vault_restore_import.tmp")
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(tmpOut).use { output -> input.copyTo(output) }
                } ?: run {
                    runOnUiThread {
                        cb.success(mapOf("ok" to false, "error" to "Unable to read selected file"))
                    }
                    return@execute
                }
                runOnUiThread {
                    cb.success(
                        mapOf(
                            "ok" to true,
                            "path" to tmpOut.absolutePath,
                            "name" to displayName
                        )
                    )
                }
            } catch (e: Exception) {
                runOnUiThread {
                    cb.success(mapOf("ok" to false, "error" to (e.message ?: "Restore read error")))
                }
            }
        }
    }
}
"""

with open(os.path.join(pkg_dir, "LiveFeedForegroundService.kt"), "w") as f:
    f.write(SERVICE_TEMPLATE.replace("__PKG__", pkg))

with open(os.path.join(pkg_dir, "KronosMiniNativeRunner.kt"), "w") as f:
    f.write(KRONOS_TEMPLATE.replace("__PKG__", pkg))

with open(os.path.join(pkg_dir, "AlertSoundNativePlayer.kt"), "w") as f:
    f.write(ALERT_SOUND_TEMPLATE.replace("__PKG__", pkg))

with open(main_kt, "w") as f:
    f.write(MAIN_TEMPLATE.replace("__PKG__", pkg))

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
    "android.permission.VIBRATE",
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

print("Patched MainActivity.kt (bg_feed + kronos_mini + vault_io + alert_sound), AlertSoundNativePlayer.kt & AndroidManifest.xml.")
