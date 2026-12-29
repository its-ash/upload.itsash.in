package com.itsash.secure

import android.Manifest
import android.app.AlarmManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.itsash.secure/control"
    private var pendingPermResult: MethodChannel.Result? = null
    private var triggeredInitialSync = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> result.success(buildStatusMap())
                    "requestNextPermission" -> requestNextPermission(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasAllMediaPermissions(): Boolean {
        if (!BackupEngine.hasPhotosPermission(this)) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_MEDIA_VIDEO)
                != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
        }
        return true
    }

    private fun hasAllFilesPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return true
        return Environment.isExternalStorageManager()
    }

    private fun hasBatteryExemption(): Boolean {
        val power = getSystemService(PowerManager::class.java)
        return power?.isIgnoringBatteryOptimizations(packageName) == true
    }

    private fun hasExactAlarmPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val alarm = getSystemService(AlarmManager::class.java) ?: return true
        return alarm.canScheduleExactAlarms()
    }

    private fun buildStatusMap(): Map<String, Boolean> {
        val photosOk = hasAllMediaPermissions()
        val allFilesOk = hasAllFilesPermission()
        val batteryOk = hasBatteryExemption()
        val exactAlarmOk = hasExactAlarmPermission()

        if (photosOk && allFilesOk && batteryOk && exactAlarmOk) {
            BackupScheduler.armNightly(applicationContext)
            if (!triggeredInitialSync) {
                triggeredInitialSync = true
                BackupEngine.triggerAsync(applicationContext)
            }
        }

        return mapOf(
            "photosGranted" to photosOk,
            "allFilesGranted" to allFilesOk,
            "batteryUnrestricted" to batteryOk,
            "exactAlarmGranted" to exactAlarmOk,
        )
    }

    private fun requestNextPermission(result: MethodChannel.Result) {
        if (!hasAllMediaPermissions()) {
            requestMediaPermissions(result)
            return
        }
        if (!hasAllFilesPermission()) {
            openAllFilesPrompt()
            result.success(null)
            return
        }
        if (!hasBatteryExemption()) {
            openBatteryOptimizationPrompt()
            result.success(null)
            return
        }
        if (!hasExactAlarmPermission()) {
            openExactAlarmPrompt()
            result.success(null)
            return
        }
        BackupScheduler.armNightly(applicationContext)
        if (!triggeredInitialSync) {
            triggeredInitialSync = true
            BackupEngine.triggerAsync(applicationContext)
        }
        result.success(null)
    }

    private fun requestMediaPermissions(result: MethodChannel.Result) {
        if (pendingPermResult != null) {
            result.success(null)
            return
        }

        val perms = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(Manifest.permission.READ_MEDIA_IMAGES)
                add(Manifest.permission.READ_MEDIA_VIDEO)
            } else {
                add(Manifest.permission.READ_EXTERNAL_STORAGE)
                if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q) {
                    add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                }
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

        val granted = hasAllMediaPermissions()
        if (!granted && permissions.isNotEmpty()) {
            val primary = permissions.first()
            if (!ActivityCompat.shouldShowRequestPermissionRationale(this, primary)) {
                openAppDetailsSettings()
            }
        }
        cb?.success(null)
    }

    private fun openAllFilesPrompt() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        runCatching {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName"),
                ),
            )
        }.onFailure {
            runCatching {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
        }
    }

    private fun openBatteryOptimizationPrompt() {
        runCatching {
            @Suppress("BatteryLife")
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName"),
                ),
            )
        }.onFailure {
            runCatching {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }
        }
    }

    private fun openExactAlarmPrompt() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        runCatching {
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                    Uri.parse("package:$packageName"),
                ),
            )
        }.onFailure {
            openAppDetailsSettings()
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

    companion object {
        private const val REQ_PHOTOS = 9601
    }
}
