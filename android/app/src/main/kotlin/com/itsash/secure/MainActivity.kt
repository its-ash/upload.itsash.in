package com.itsash.secure

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.itsash.secure/control"
    private val bgExecutor = Executors.newSingleThreadExecutor()
    private var pendingPermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> {
                        bgExecutor.execute {
                            val map = buildStatusMap()
                            runOnUiThread { result.success(map) }
                        }
                    }

                    "requestPhotosPermission" -> requestPhotos(result)

                    "requestBatteryExemption" -> {
                        openBatteryOptimizationPrompt()
                        result.success(null)
                    }

                    "configureServer" -> {
                        val url = call.argument<String>("serverUrl")?.trim().orEmpty()
                        val rawToken = call.argument<String>("token")?.trim().orEmpty()
                        val devName = call.argument<String>("deviceName")?.trim().orEmpty()
                        configureServerAsync(url, rawToken, devName, result)
                    }

                    "updateSchedule" -> {
                        val prefs = SecurePrefs(this)
                        prefs.nightHour = call.argument<Int>("nightHour") ?: prefs.nightHour
                        prefs.wifiOnly = call.argument<Boolean>("wifiOnly") ?: prefs.wifiOnly
                        BackupScheduler.armNightly(this)
                        result.success(null)
                    }

                    "triggerSyncNow" -> {
                        BackupScheduler.armNightly(this)
                        BackupEngine.triggerAsync(this)
                        result.success(null)
                    }

                    "getMediaScanAccess" -> result.success(MediaScanEngine.hasAllFilesAccess(this))

                    "requestMediaScanAccess" -> {
                        openAllFilesAccessSettings()
                        result.success(null)
                    }

                    "startMediaScan" -> {
                        bgExecutor.execute {
                            val json = runCatching {
                                MediaScanEngine.toJson(MediaScanEngine.scanBlocking(applicationContext))
                            }.getOrElse {
                                JSONObject().put("error", it.localizedMessage ?: it.javaClass.simpleName)
                            }
                            runOnUiThread { result.success(json.toString()) }
                        }
                    }

                    "recoverMedia" -> {
                        val paths = call.argument<ArrayList<String>>("paths") ?: ArrayList()
                        bgExecutor.execute {
                            val restored = runCatching {
                                MediaScanEngine.recoverBlocking(applicationContext, paths)
                            }.getOrElse { -1 }
                            runOnUiThread { result.success(restored) }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun buildStatusMap(): Map<String, Any?> {
        val prefs = SecurePrefs(this)
        val power = getSystemService(PowerManager::class.java)
        val photosOk = BackupEngine.hasPhotosPermission(this)
        val batteryOk = power?.isIgnoringBatteryOptimizations(packageName) == true

        val totalPhotos = if (photosOk) {
            BackupEngine.countDevicePhotosQuick(this).also { prefs.cachedTotalPhotos = it }
        } else {
            prefs.cachedTotalPhotos
        }

        val syncedPhotos = if (photosOk) {
            SyncDb(this).use { it.countSynced() }.coerceAtMost(totalPhotos)
        } else {
            0
        }

        if (photosOk && batteryOk && prefs.isConfigured) {
            BackupScheduler.armNightly(this)
        }

        return mapOf(
            "photosGranted" to photosOk,
            "batteryUnrestricted" to batteryOk,
            "configured" to prefs.isConfigured,
            "serverUrl" to prefs.serverUrl,
            "hasToken" to prefs.hasToken,
            "deviceId" to prefs.deviceId,
            "deviceName" to prefs.deviceName,
            "deviceModel" to prefs.hardwareModel,
            "wifiOnly" to prefs.wifiOnly,
            "nightHour" to prefs.nightHour,
            "syncing" to BackupEngine.isSyncing,
            "totalPhotos" to totalPhotos,
            "syncedPhotos" to syncedPhotos,
            "lastSyncAt" to prefs.lastSyncAt,
            "lastUploadedCount" to prefs.lastUploadedCount,
            "lastError" to prefs.lastError,
        )
    }

    private fun requestPhotos(result: MethodChannel.Result) {
        if (BackupEngine.hasPhotosPermission(this)) {
            result.success(true)
            return
        }
        if (pendingPermResult != null) {
            result.success(false)
            return
        }

        val perms = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(Manifest.permission.READ_MEDIA_IMAGES)
            } else {
                add(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(Manifest.permission.ACCESS_MEDIA_LOCATION)
            }
        }.toTypedArray()

        pendingPermResult = result
        ActivityCompat.requestPermissions(this, perms, REQ_PHOTOS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_PHOTOS) return
        val cb = pendingPermResult
        pendingPermResult = null

        val granted = BackupEngine.hasPhotosPermission(this)
        if (!granted && permissions.isNotEmpty()) {
            val primary = permissions.first()
            if (!ActivityCompat.shouldShowRequestPermissionRationale(this, primary)) {
                openAppDetailsSettings()
            }
        }
        cb?.success(granted)
    }

    private fun openAllFilesAccessSettings() {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val intent = android.content.Intent(
                    android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName"),
                )
                startActivity(intent)
            } else {
                openAppDetailsSettings()
            }
        }.onFailure { openAppDetailsSettings() }
    }

    private fun openBatteryOptimizationPrompt() {
        val power = getSystemService(PowerManager::class.java)
        if (power?.isIgnoringBatteryOptimizations(packageName) == true) return
        runCatching {
            @Suppress("BatteryLife")
            val intent = Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName"),
            )
            startActivity(intent)
        }.onFailure {
            runCatching {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }
        }
    }

    private fun openAppDetailsSettings() {
        runCatching {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName"),
                ),
            )
        }
    }

    private fun configureServerAsync(
        serverUrl: String,
        rawToken: String,
        deviceName: String,
        result: MethodChannel.Result,
    ) {
        val prefs = SecurePrefs(this)
        val effectiveToken = rawToken.ifEmpty { prefs.getToken().orEmpty() }
        if (effectiveToken.isBlank()) {
            result.success("Enter a valid server access token.")
            return
        }
        val effectiveName = deviceName.ifEmpty { prefs.deviceName }
        val devId = prefs.deviceId
        val model = prefs.hardwareModel

        bgExecutor.execute {
            val err = BackupEngine.pingServer(
                serverUrl = serverUrl,
                token = effectiveToken,
                deviceId = devId,
                deviceName = effectiveName,
                deviceModel = model,
            )
            if (err == null) {
                prefs.serverUrl = serverUrl
                if (rawToken.isNotEmpty()) prefs.saveToken(rawToken)
                prefs.deviceName = effectiveName
                BackupScheduler.armNightly(applicationContext)
                BackupEngine.triggerAsync(applicationContext)
            }
            runOnUiThread { result.success(err) }
        }
    }

    override fun onDestroy() {
        bgExecutor.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val REQ_PHOTOS = 9601
    }
}
