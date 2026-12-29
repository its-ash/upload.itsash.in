package com.itsash.secure

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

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

    val hasToken: Boolean
        get() = !getToken().isNullOrBlank()

    val isConfigured: Boolean
        get() = serverUrl.isNotBlank() && hasToken

    fun saveToken(rawToken: String) {
        val clean = rawToken.trim()
        if (clean.isEmpty()) return
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        val ct = cipher.doFinal(clean.toByteArray(Charsets.UTF_8))
        prefs.edit()
            .putString("token_ct", Base64.encodeToString(ct, Base64.NO_WRAP))
            .putString("token_iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .apply()
    }

    fun getToken(): String? {
        val ctB64 = prefs.getString("token_ct", null) ?: return null
        val ivB64 = prefs.getString("token_iv", null) ?: return null
        return runCatching {
            val ct = Base64.decode(ctB64, Base64.NO_WRAP)
            val iv = Base64.decode(ivB64, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateSecretKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ct), Charsets.UTF_8)
        }.getOrNull()
    }

    private fun getOrCreateSecretKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = ks.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey

        val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGen.init(spec)
        return keyGen.generateKey()
    }

    companion object {
        const val DEFAULT_SERVER_URL = "https://upload.itsash.in"
        private const val KEY_ALIAS = "secure_server_token_key_v1"
    }
}
