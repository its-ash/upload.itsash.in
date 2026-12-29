package com.itsash.secure

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private data class DevicePhoto(
    val mediaId: Long,
    val contentUri: Uri,
    val fileName: String,
    val bucketName: String,
    val relativePath: String,
    val mimeType: String,
    val sizeBytes: Long,
    val dateModified: Long,
    val takenAtMs: Long,
)

private data class HashedDevicePhoto(
    val photo: DevicePhoto,
    val sha256: String,
)

object BackupEngine {
    private val syncing = AtomicBoolean(false)
    private val executor = Executors.newSingleThreadExecutor()

    /** App upload token domain, mirrored in secure/server/src/auth.rs. */
    private const val TOKEN_PREFIX = "secure-upload-v1:its-ash"

    val isSyncing: Boolean
        get() = syncing.get()

    fun hasPhotosPermission(context: Context): Boolean {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        return ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
    }

    /**
     * Bearer token sent to the server: SHA-256 of the tagged domain string
     * below. It is the same constant in the server code, so phones ship
     * configured and the user never sees a token field. This token can only
     * upload (ping / check / photos) — the console and destructive endpoints
     * still need the operator's private SECURE_TOKEN.
     */
    fun phoneToken(): String {
        val data = TOKEN_PREFIX.toByteArray(Charsets.UTF_8)
        val digest = MessageDigest.getInstance("SHA-256")
        return digest.digest(data).joinToString("") { "%02x".format(it) }
    }

    fun countDevicePhotosQuick(context: Context): Int {
        if (!hasPhotosPermission(context)) return 0
        return runCatching {
            val sel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                "${MediaStore.Images.Media.SIZE} > 0 AND ${MediaStore.Images.Media.IS_PENDING} = 0"
            } else {
                "${MediaStore.Images.Media.SIZE} > 0"
            }
            context.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Images.Media._ID),
                sel,
                null,
                null,
            )?.use { it.count } ?: 0
        }.getOrDefault(0)
    }

    fun pingServer(
        serverUrl: String,
        token: String,
        deviceId: String,
        deviceName: String,
        deviceModel: String,
    ): String? {
        val cleanUrl = serverUrl.trim().trimEnd('/')
        if (!cleanUrl.startsWith("http://") && !cleanUrl.startsWith("https://")) {
            return "Server URL must start with http:// or https://"
        }
        return runCatching {
            val conn = (URL("$cleanUrl/api/v1/ping").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 10_000
                readTimeout = 10_000
                doOutput = true
                setRequestProperty("Authorization", "Bearer $token")
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
            val payload = JSONObject().apply {
                put("device_id", deviceId)
                put("device_name", deviceName)
                put("model", deviceModel)
                put("android_version", Build.VERSION.RELEASE ?: "")
            }.toString().toByteArray(Charsets.UTF_8)

            conn.outputStream.use { it.write(payload) }
            val code = conn.responseCode
            conn.disconnect()
            when (code) {
                in 200..299 -> null
                401, 403 -> "Invalid server access token."
                else -> "Server returned HTTP $code."
            }
        }.getOrElse { e ->
            "Cannot reach server: ${e.localizedMessage ?: e.javaClass.simpleName}"
        }
    }

    fun triggerAsync(context: Context, onFinished: ((Boolean) -> Unit)? = null) {
        val appCtx = context.applicationContext
        executor.execute {
            val ok = runBackupBlocking(appCtx) { false }
            onFinished?.invoke(ok)
        }
    }

    /**
     * Runs a complete silent backup pass. Returns true if completed cleanly, false if retry needed.
     */
    fun runBackupBlocking(context: Context, shouldStop: () -> Boolean): Boolean {
        if (!syncing.compareAndSet(false, true)) return true
        val prefs = SecurePrefs(context)
        val db = SyncDb(context)

        try {
            if (!hasPhotosPermission(context) || !prefs.isConfigured) {
                return true
            }
            val baseUrl = prefs.serverUrl
            val token = phoneToken()

            val allPhotos = queryAllDeviceImages(context)
            prefs.cachedTotalPhotos = allPhotos.size
            db.pruneRemovedMedia(allPhotos.mapTo(HashSet(allPhotos.size)) { it.mediaId })

            val cached = db.loadAll()
            val pending = ArrayList<HashedDevicePhoto>()

            for (photo in allPhotos) {
                if (shouldStop()) return false
                val existing = cached[photo.mediaId]
                if (existing != null &&
                    existing.sizeBytes == photo.sizeBytes &&
                    existing.dateModified == photo.dateModified
                ) {
                    if (!existing.serverSynced) {
                        pending.add(HashedDevicePhoto(photo, existing.sha256))
                    }
                    continue
                }

                val hash = computeSha256(context, photo.contentUri) ?: continue
                db.upsertHashed(photo.mediaId, photo.sizeBytes, photo.dateModified, hash)
                pending.add(HashedDevicePhoto(photo, hash))
            }

            if (pending.isEmpty()) {
                prefs.lastSyncAt = System.currentTimeMillis()
                prefs.lastUploadedCount = 0
                prefs.lastError = null
                return true
            }

            var uploadedCount = 0

            for (batch in pending.chunked(150)) {
                if (shouldStop()) return false

                val missingSet = checkMissingBatch(
                    baseUrl = baseUrl,
                    token = token,
                    prefs = prefs,
                    batch = batch,
                )

                val batchHashes = batch.mapTo(HashSet()) { it.sha256 }
                val alreadyOnServer = batchHashes.filterNot { missingSet.contains(it) }
                db.markHashesSynced(alreadyOnServer)

                // Upload each unique missing hash once per batch
                val uploadedInBatch = HashSet<String>()
                for (item in batch) {
                    if (shouldStop()) return false
                    if (!missingSet.contains(item.sha256)) continue
                    if (uploadedInBatch.contains(item.sha256)) continue

                    uploadSinglePhoto(
                        context = context,
                        baseUrl = baseUrl,
                        token = token,
                        prefs = prefs,
                        item = item,
                    )
                    uploadedInBatch.add(item.sha256)
                    db.markHashesSynced(listOf(item.sha256))
                    uploadedCount += 1
                }
            }

            prefs.lastSyncAt = System.currentTimeMillis()
            prefs.lastUploadedCount = uploadedCount
            prefs.lastError = null
            return true
        } catch (e: Throwable) {
            prefs.lastError = e.localizedMessage ?: e.javaClass.simpleName
            return false
        } finally {
            db.close()
            syncing.set(false)
        }
    }

    private fun queryAllDeviceImages(context: Context): List<DevicePhoto> {
        val out = ArrayList<DevicePhoto>()
        val projection = buildList {
            add(MediaStore.Images.Media._ID)
            add(MediaStore.Images.Media.DISPLAY_NAME)
            add(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            add(MediaStore.Images.Media.MIME_TYPE)
            add(MediaStore.Images.Media.SIZE)
            add(MediaStore.Images.Media.DATE_MODIFIED)
            add(MediaStore.Images.Media.DATE_TAKEN)
            add(MediaStore.Images.Media.DATE_ADDED)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(MediaStore.Images.Media.RELATIVE_PATH)
            }
        }.toTypedArray()

        val selection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            "${MediaStore.Images.Media.SIZE} > 0 AND ${MediaStore.Images.Media.IS_PENDING} = 0"
        } else {
            "${MediaStore.Images.Media.SIZE} > 0"
        }

        context.contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            null,
            "${MediaStore.Images.Media.DATE_ADDED} ASC",
        )?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
            val bucketCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
            val modCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_MODIFIED)
            val takenCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
            val addedCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED)
            val relCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                c.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
            } else {
                -1
            }

            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val baseUri = ContentUris.withAppendedId(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    id,
                )
                val fileName = c.getString(nameCol)?.takeIf { it.isNotBlank() } ?: "IMG_$id.jpg"
                val bucket = c.getString(bucketCol)?.takeIf { it.isNotBlank() } ?: "Photos"
                val mime = c.getString(mimeCol)?.takeIf { it.isNotBlank() } ?: "image/jpeg"
                val size = c.getLong(sizeCol)
                val dateMod = c.getLong(modCol)
                val dateTaken = c.getLong(takenCol)
                val dateAddedSec = c.getLong(addedCol)
                val relPath = if (relCol >= 0) c.getString(relCol).orEmpty() else "$bucket/"
                val effectiveTakenMs = when {
                    dateTaken > 0L -> dateTaken
                    dateAddedSec > 0L -> dateAddedSec * 1000L
                    dateMod > 0L -> dateMod * 1000L
                    else -> System.currentTimeMillis()
                }

                out.add(
                    DevicePhoto(
                        mediaId = id,
                        contentUri = baseUri,
                        fileName = fileName,
                        bucketName = bucket,
                        relativePath = relPath,
                        mimeType = mime,
                        sizeBytes = size,
                        dateModified = dateMod,
                        takenAtMs = effectiveTakenMs,
                    ),
                )
            }
        }
        return out
    }

    private fun openOriginalStream(context: Context, uri: Uri): InputStream? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val hasMediaLoc = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_MEDIA_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
            if (hasMediaLoc) {
                runCatching {
                    return context.contentResolver.openInputStream(
                        MediaStore.setRequireOriginal(uri),
                    )
                }
            }
        }
        return runCatching { context.contentResolver.openInputStream(uri) }.getOrNull()
    }

    private fun computeSha256(context: Context, uri: Uri): String? {
        val stream = openOriginalStream(context, uri) ?: return null
        stream.use { input ->
            val digest = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
                total += n
            }
            if (total == 0L) return null
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
    }

    private fun checkMissingBatch(
        baseUrl: String,
        token: String,
        prefs: SecurePrefs,
        batch: List<HashedDevicePhoto>,
    ): Set<String> {
        val itemsJson = JSONArray()
        for (entry in batch) {
            itemsJson.put(
                JSONObject().apply {
                    put("sha256", entry.sha256)
                    put("file_name", entry.photo.fileName)
                    put("bucket_name", entry.photo.bucketName)
                    put("relative_path", entry.photo.relativePath)
                    put("mime_type", entry.photo.mimeType)
                    put("size_bytes", entry.photo.sizeBytes)
                    put("taken_at", entry.photo.takenAtMs)
                },
            )
        }

        val reqBody = JSONObject().apply {
            put("device_id", prefs.deviceId)
            put("device_name", prefs.deviceName)
            put("model", prefs.hardwareModel)
            put("android_version", Build.VERSION.RELEASE ?: "")
            put("items", itemsJson)
        }.toString().toByteArray(Charsets.UTF_8)

        val conn = (URL("$baseUrl/api/v1/check").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 15_000
            readTimeout = 30_000
            doOutput = true
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
        }

        try {
            conn.outputStream.use { it.write(reqBody) }
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("Batch check failed with HTTP $code")
            }
            val respText = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            val json = JSONObject(respText)
            val arr = json.optJSONArray("missing") ?: JSONArray()
            val out = HashSet<String>(arr.length())
            for (i in 0 until arr.length()) {
                out.add(arr.getString(i).lowercase())
            }
            return out
        } finally {
            conn.disconnect()
        }
    }

    private fun encHeader(value: String): String =
        URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    private fun uploadSinglePhoto(
        context: Context,
        baseUrl: String,
        token: String,
        prefs: SecurePrefs,
        item: HashedDevicePhoto,
    ) {
        val stream = openOriginalStream(context, item.photo.contentUri)
            ?: throw IllegalStateException("Unable to open ${item.photo.fileName}")

        val conn = (URL("$baseUrl/api/v1/photos/${item.sha256}").openConnection() as HttpURLConnection).apply {
            requestMethod = "PUT"
            connectTimeout = 20_000
            readTimeout = 120_000
            doOutput = true
            setChunkedStreamingMode(64 * 1024)
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Content-Type", item.photo.mimeType)
            setRequestProperty("X-Device-Id", encHeader(prefs.deviceId))
            setRequestProperty("X-Device-Name", encHeader(prefs.deviceName))
            setRequestProperty("X-Device-Model", encHeader(prefs.hardwareModel))
            setRequestProperty("X-Android-Version", encHeader(Build.VERSION.RELEASE ?: ""))
            setRequestProperty("X-File-Name", encHeader(item.photo.fileName))
            setRequestProperty("X-Bucket-Name", encHeader(item.photo.bucketName))
            setRequestProperty("X-Relative-Path", encHeader(item.photo.relativePath))
            setRequestProperty("X-Mime-Type", item.photo.mimeType)
            setRequestProperty("X-Taken-At", item.photo.takenAtMs.toString())
        }

        try {
            stream.use { input ->
                conn.outputStream.use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        output.write(buf, 0, n)
                    }
                    output.flush()
                }
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                val errBody = runCatching {
                    conn.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull().orEmpty()
                throw IllegalStateException("Upload HTTP $code $errBody".trim())
            }
        } finally {
            conn.disconnect()
        }
    }
}
