package com.itsash.secure

import android.content.Context
import android.os.Build
import java.util.UUID

class SecurePrefs(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("secure_prefs", Context.MODE_PRIVATE)

    val deviceId: String
        get() {
            val existing = prefs.getString("device_id", null)
            if (!existing.isNullOrBlank()) return existing
            val created = UUID.randomUUID().toString()
            prefs.edit().putString("device_id", created).apply()
            return created
        }

    val hardwareModel: String
        get() {
            val mfg = Build.MANUFACTURER?.trim().orEmpty()
            val mod = Build.MODEL?.trim().orEmpty()
            return when {
                mod.isEmpty() -> "Android Phone"
                mfg.isEmpty() || mod.startsWith(mfg, ignoreCase = true) ->
                    mod.replaceFirstChar { it.uppercase() }
                else -> "${mfg.replaceFirstChar { it.uppercase() }} $mod"
            }
        }

    var deviceName: String
        get() = prefs.getString("device_name", null)?.takeIf { it.isNotBlank() } ?: hardwareModel
        set(value) = prefs.edit().putString("device_name", value.trim()).apply()

    var serverUrl: String
        get() = prefs.getString("server_url", DEFAULT_SERVER_URL)?.trim()
            ?.takeIf { it.isNotEmpty() } ?: DEFAULT_SERVER_URL
        set(value) = prefs.edit().putString("server_url", value.trim().trimEnd('/')).apply()

    var nightHour: Int
        get() = prefs.getInt("night_hour", 2).coerceIn(0, 23)
        set(value) = prefs.edit().putInt("night_hour", value.coerceIn(0, 23)).apply()

    var wifiOnly: Boolean
        get() = prefs.getBoolean("wifi_only", false)
        set(value) = prefs.edit().putBoolean("wifi_only", value).apply()

    var lastSyncAt: Long
        get() = prefs.getLong("last_sync_at", 0L)
        set(value) = prefs.edit().putLong("last_sync_at", value).apply()

    var lastUploadedCount: Int
        get() = prefs.getInt("last_uploaded_count", 0)
        set(value) = prefs.edit().putInt("last_uploaded_count", value).apply()

    var lastError: String?
        get() = prefs.getString("last_error", null)
        set(value) = prefs.edit().putString("last_error", value).apply()

    var cachedTotalPhotos: Int
        get() = prefs.getInt("cached_total_photos", 0)
        set(value) = prefs.edit().putInt("cached_total_photos", value).apply()

    /** True once the user saved a device name; the only setup step. */
    val isConfigured: Boolean
        get() = deviceName.isNotBlank()

    /**
     * The upload-only token baked into the app (BackupEngine.phoneToken).
     * The old encrypted token material (token_ct / token_iv) is ignored and
     * wiped, so pre-v1.0.3 installs keep working without any prompt.
     */
    fun clearLegacyToken() {
        prefs.edit().remove("token_ct").remove("token_iv").apply()
    }

    fun saveDeviceName(rawName: String) {
        val clean = rawName.trim()
        if (clean.isNotEmpty()) deviceName = clean
        clearLegacyToken()
    }

    fun saveToken(rawToken: String) {
        // Kept for binary compatibility with callers compiled against older
        // builds; tokens are no longer stored (the app token is baked in).
        clearLegacyToken()
    }

    companion object {
        const val DEFAULT_SERVER_URL = "https://upload.itsash.in"
    }
}
