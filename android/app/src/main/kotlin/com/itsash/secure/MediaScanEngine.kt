package com.itsash.secure

import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One hidden, trashed, app-hidden or renamed photo/video found by [MediaScanEngine.scan].
 */
data class FoundMedia(
    val path: String,
    val kind: String, // "image" or "video"
    val signatureExt: String, // extension implied by the file's bytes
    val sizeBytes: Long,
    val dateModifiedMs: Long,
    val reason: String, // hidden | trashed | app_hidden | renamed | unindexed
    val sourceApp: String?, // best-effort label, e.g. "WhatsApp"
    val folder: String, // parent folder name
    val inMediaStore: Boolean, // visible in the gallery index
)

/**
 * On-device scanner for media that does not show up in the gallery:
 *
 * - files in dot-folders or under a `.nomedia` marker (Vault-style hides),
 * - files inside other apps' private `Android/data` / `Android/obb` trees and
 *   per-app media folders (WhatsApp `.Statuses`, Telegram, Signal, ...),
 * - trash folders (`LOST.DIR`, `.trash*`, recycle bins) and MediaStore trash,
 * - files whose bytes prove a different type than the extension (`.bin`,
 *   `.dat`, extension-less): a signature, never the name, decides what it is,
 * - media missing from the MediaStore index entirely.
 *
 * Read-only: nothing is copied, moved or modified during a scan. Recovery is a
 * separate user action (`MediaStore.insert` into `Pictures/Secure Recovered`).
 */
object MediaScanEngine {
    private val running = AtomicBoolean(false)

    val isScanning: Boolean
        get() = running.get()

    /** Files smaller than this are never reported (noise: thumbs in DBs etc.). */
    private const val MIN_SIZE = 24L

    /** Skip huge folders from the walk when the scan has already found plenty. */
    private const val MAX_RESULTS = 5000

    fun hasAllFilesAccess(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { Environment.isExternalStorageManager() }.getOrDefault(false)
        } else {
            androidx.core.content.ContextCompat.checkSelfPermission(
                context,
                android.Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == android.content.pm.PackageManager.PERMISSION_GRANTED
        }
    }

    // ───────────────────────── scanning ─────────────────────────

    /**
     * Walks shared storage and returns the media worth reporting. Runs on the
     * caller's thread; call from a background executor.
     */
    fun scanBlocking(context: Context): List<FoundMedia> {
        if (!running.compareAndSet(false, true)) return emptyList()
        try {
            val out = LinkedHashMap<String, FoundMedia>()
            val known = mediaStorePaths(context)

            // 1. Shared-storage walk (needs All files access on Android 11+).
            val roots = listOfNotNull(
                Environment.getExternalStorageDirectory()?.takeIf { it.canRead() },
                buildList {
                    @Suppress("DEPRECATION")
                    val secondary = System.getenv("SECONDARY_STORAGE")
                    if (!secondary.isNullOrBlank()) {
                        secondary.split(':').forEach { p ->
                            val f = File(p.trim())
                            if (f.canRead()) add(f)
                        }
                    }
                }.firstOrNull(),
            )

            for (root in roots) {
                walk(
                    root = root,
                    depth = 0,
                    onFile = { f -> consider(f, known, out) },
                )
            }
            return out.values.filter { it.sizeBytes >= MIN_SIZE }.take(MAX_RESULTS)
        } finally {
            running.set(false)
            noMediaCache.clear()
        }
    }

    /** Per-directory `.nomedia` verdicts for the current scan. */
    private val noMediaCache = HashMap<String, Boolean>()

    private fun walk(
        root: File,
        depth: Int,
        onFile: (File) -> Unit,
    ) {
        if (depth > 14) return
        val children = runCatching { root.listFiles() }.getOrNull() ?: return
        for (child in children) {
            if (child.isDirectory) {
                val name = child.name
                // Never descend into our own recovered folder or the app's sandbox.
                if (name == "Secure Recovered" || name == "Secure") continue
                if (child.absolutePath.startsWith("/proc") ||
                    child.absolutePath.startsWith("/sys") ||
                    child.absolutePath.startsWith("/dev")
                ) {
                    continue
                }
                walk(child, depth + 1, onFile)
            } else {
                runCatching { onFile(child) }
            }
        }
    }

    /** Decides whether a file belongs in the scan result. The MediaStore
     *  index is intentionally not consulted for hidden/trashed/app-private
     *  files (they are interesting regardless of index state); it matters
     *  only for the last resort: normal-looking media that the gallery
     *  never indexed. */
    private fun consider(
        f: File,
        known: Set<String>,
        out: LinkedHashMap<String, FoundMedia>,
    ) {
        val path = f.absolutePath
        if (out.containsKey(path)) return
        if (!f.isFile || !f.canRead()) return
        val size = f.length()
        if (size < MIN_SIZE || size > 8L * 1024 * 1024 * 1024) return

        val dirs = folderParts(path)
        val name = f.name
        val ext = f.extension.ifBlank { "" }
        val sig = sniff(f) ?: return

        // 1. Signature decides the real type; the name is never trusted.
        val kind = if (MEDIA_IMAGE_SIGS.contains(sig)) "image" else "video"
        val matchesName = ext.equals(sig, ignoreCase = true) || aliasOf(ext).contains(sig)

        // Documents / audio containers are not media: report them only when
        // they are disguised as a media file (a common hide trick).
        if (sig in NON_MEDIA_SIGS && !DISGUISE_MEDIA_EXTS.contains(ext.lowercase())) return

        val underNoMedia = hasNoMediaAbove(f.parentFile)
        val hiddenDir = dirs.any { it.startsWith(".") }
        val trashedDir = dirs.any(TRASH_DIRS::contains) || TRASH_NAME.matches(name)
        val pendingName = PENDING_NAME.matches(name)
        val appPrivate = "/Android/data/" in "/$path/" || "/Android/obb/" in "/$path/"
        val inStore = known.contains(path)

        val reason = when {
            trashedDir -> "trashed"
            pendingName -> "trashed" // interrupted write, usually the only copy
            hiddenDir -> "hidden"
            underNoMedia -> "hidden"
            appPrivate -> "app_hidden"
            !matchesName -> "renamed"
            !inStore -> "unindexed"
            else -> return // normal gallery file: not interesting here
        }

        // Cache-ish folders are noise unless trashed or disguised.
        if (CACHE_DIRS.any(dirs::contains) && reason !in setOf("trashed", "renamed")) return

        out[path] = FoundMedia(
            path = path,
            kind = kind,
            signatureExt = sig,
            sizeBytes = size,
            dateModifiedMs = f.lastModified(),
            reason = reason,
            sourceApp = sourceAppFor(dirs),
            folder = f.parentFile?.name.orEmpty(),
            inMediaStore = inStore,
        )
    }

    // ───────────────────────── binary sniffing ─────────────────────────

    /** Reads the first bytes of [f]; null when unreadable or empty. */
    private fun readHead(f: File): ByteArray? {
        val bytes = ByteArray(4096)
        var n = 0
        runCatching {
            FileInputStream(f).use { input ->
                var total = 0
                while (total < bytes.size) {
                    val r = input.read(bytes, total, bytes.size - total)
                    if (r <= 0) break
                    total += r
                }
                n = total
            }
        }.onFailure { return null }
        if (n < 12) return null
        return bytes.copyOf(n)
    }

    /** Reads the first bytes of [f] and returns the signature-detected
     *  extension (`jpg`, `png`, `mp4`, ...), or null when the header matches
     *  no known signature. */
    private fun sniff(f: File): String? {
        val head = readHead(f) ?: return null
        if (head.size < 12) return null
        return when {
            head[0] == 0xFF.toByte() && head[1] == 0xD8.toByte() && head[2] == 0xFF.toByte() -> "jpg"
            starts(head, byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)) -> "png"
            starts(head, "GIF87a".toByteArray()) || starts(head, "GIF89a".toByteArray()) -> "gif"
            starts(head, "RIFF".toByteArray()) && startsAt(head, "WEBP".toByteArray(), 8) -> "webp"
            starts(head, "RIFF".toByteArray()) && startsAt(head, "AVI ".toByteArray(), 8) -> "avi"
            starts(head, "RIFF".toByteArray()) && startsAt(head, "WAVE".toByteArray(), 8) -> "wav"
            startsAt(head, "ftyp".toByteArray(), 4) -> ftypSig(head)
            starts(head, "RIFF".toByteArray()) -> null
            starts(head, "FLV".toByteArray()) && head[3] == 0x01.toByte() -> "flv"
            starts(head, byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte())) -> ebmlSig(head)
            starts(head, byteArrayOf(0x30, 0x26, 0xB2.toByte(), 0x75.toByte(), 0x8E.toByte(), 0x66, 0xCF.toByte(), 0x11.toByte())) -> "wmv"
            starts(head, byteArrayOf(0x00, 0x00, 0x01, 0xBA.toByte())) -> "mpg"
            starts(head, byteArrayOf(0x00, 0x00, 0x01, 0xB3.toByte())) -> "mpg"
            starts(head, "8BPS".toByteArray()) -> "psd"
            starts(head, "%PDF-".toByteArray()) -> "pdf"
            starts(head, "PK".toByteArray()) && head[2] == 3.toByte() && head[3] == 4.toByte() -> "zip"
            starts(head, "SQLite format 3".toByteArray()) -> "sqlite"
            starts(head, "II* ".toByteArray()) || starts(head, "MM  ".toByteArray()) -> "tif"
            starts(head, "BM".toByteArray()) -> "bmp"
            starts(head, "fLaC".toByteArray()) -> "flac"
            starts(head, "OggS".toByteArray()) -> "ogg"
            else -> null
        }
    }

    private fun ftypSig(head: ByteArray): String? {
        val major = String(head, 8, 4, Charsets.US_ASCII)
        val brands = mutableSetOf(major)
        var i = 16
        while (i + 4 <= head.size) {
            brands.add(String(head, i, 4, Charsets.US_ASCII))
            i += 4
        }
        val heicBrands = setOf("heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs")
        return when {
            major == "avif" || major == "avis" || brands.contains("avif") -> "avif"
            brands.any(heicBrands::contains) -> "heic"
            major == "mif1" || major == "msf1" -> "heif"
            major == "qt  " -> "mov"
            major.startsWith("3g2") -> "3gp2"
            major.startsWith("3g") -> "3gp"
            major.startsWith("M4V") -> "m4v"
            major in setOf("M4A ", "M4B ", "M4P ", "F4A ", "F4B ") -> "m4a"
            brands.contains("webm") -> "webm"
            else -> "mp4"
        }
    }

    private fun ebmlSig(head: ByteArray): String {
        // DocType lives in an EBML element id 0x4282, usually within 64 bytes.
        for (start in 4 until (head.size - 5).coerceAtMost(96)) {
            if (head[start] == 0x42.toByte() && head[start + 1] == 0x82.toByte()) {
                var len = head[start + 2].toInt() and 0x7F
                if (head[start + 2] < 0.toByte()) len = (len and 0x3F)
                if (len in 4..16 && start + 3 + len <= head.size) {
                    val doc = String(head, start + 3, len, Charsets.US_ASCII)
                    if (doc.startsWith("webm")) return "webm"
                }
            }
        }
        return "mkv"
    }

    private val MEDIA_IMAGE_SIGS = setOf("jpg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "psd")
    private val NON_MEDIA_SIGS = setOf("pdf", "zip", "sqlite", "ogg", "flac", "wav", "m4a")

    /** Extensions a file named like this is allowed to have. */
    private fun aliasOf(ext: String): Set<String> = when (ext.lowercase()) {
        "jpg", "jpeg" -> setOf("jpg")
        "jpe" -> setOf("jpg")
        "tif", "tiff" -> setOf("tif")
        "mpg", "mpeg" -> setOf("mpg")
        "3gpp", "3gp" -> setOf("3gp")
        "3gpp2", "3g2" -> setOf("3gp2")
        "wmv" -> setOf("wmv", "asf", "wm")
        else -> setOf(ext.lowercase())
    }

    /** Media extensions that make a disguised document worth reporting. */
    private val DISGUISE_MEDIA_EXTS = setOf(
        "jpg", "jpeg", "png", "gif", "webp", "heic", "mp4", "mov", "3gp", "mkv", "avi", "wmv",
    )

    private val TRASH_NAME = Regex("^\\.trashed-(\\d{9,11})-(.+)$")

    private val PENDING_NAME = Regex("^\\.pending-(\\d{9,11})-(.+)$")

    private val TRASH_DIRS = setOf(
        ".trash", ".trashes", "trash", ".trashbin", ".recycle", ".recyclebin",
        "recycle bin", "recyclebin", ".globaltrash", ".localtrash", ".deleted",
        "recentlydeleted", "recently deleted", ".recently_deleted", "lost.dir",
        "lost+found", ".recentlydeleted", "deleted", ".trashed", "bin", ".bin",
    )

    private val CACHE_DIRS = setOf(
        "cache", ".cache", "caches", "code_cache", ".thumbnails", "thumbnails",
        "thumbs", "thumbnail", "imagecache", "image_cache", "img_cache", "glide",
        "image_manager_disk_cache", "fresco", "picasso-cache", "tmp", "temp",
        ".temp", ".tmp", "diskcache", "http-cache", "exo", "exoplayer",
        "video_cache", "videocache", ".videocache", "mediacache", ".shared",
    )

    private fun hasNoMediaAbove(dir: File?): Boolean {
        val visited = ArrayList<String>(16)
        var d = dir
        var hops = 0
        while (d != null && hops < 16) {
            val path = d.absolutePath
            val verdict = noMediaCache[path]
            if (verdict != null) return verdict
            visited.add(path)
            val has = runCatching { File(d, ".nomedia").exists() }.getOrDefault(false)
            if (has) {
                // Every file below this folder is hidden too.
                noMediaCache[path] = true
                return true
            }
            // Do not cross the shared-storage root upward.
            if (path == Environment.getExternalStorageDirectory()?.absolutePath) break
            d = d.parentFile
            hops++
        }
        // No marker anywhere along the chain: remember it for every folder on it.
        for (p in visited) noMediaCache[p] = false
        return false
    }

    private fun folderParts(path: String): List<String> =
        path.split('/').filter { it.isNotEmpty() }

    private fun folderPath(path: String): List<String> =
        folderParts(path).dropLast(1)

    /** Best-effort app / folder label. Mirrors the RecoverX table. */
    private fun sourceAppFor(lowerDirs: List<String>): String? {
        val joined = "/${lowerDirs.joinToString("/") { it.lowercase() }}/"
        fun has(s: String) = joined.contains(s)
        return when {
            has("/.statuses/") -> "WhatsApp Status"
            has("com.whatsapp.w4b") -> "WhatsApp Business"
            has("whatsapp") -> "WhatsApp"
            has("telegram") -> "Telegram"
            has("org.thoughtcrime.securesms") || has("/signal") -> "Signal"
            has("instagram") -> "Instagram"
            has("com.facebook.orca") || has("/messenger") -> "Messenger"
            has("com.facebook") -> "Facebook"
            has("snapchat") -> "Snapchat"
            has("viber") -> "Viber"
            has("tencent/micromsg") || has("wechat") -> "WeChat"
            has("jp.naver.line") -> "LINE"
            has("com.google.android.apps.photos") -> "Google Photos"
            has("miui/gallery") -> "MIUI Gallery"
            has("lost.dir") -> "LOST.DIR"
            has("com.android.camera") -> "Camera"
            has("screenshots") -> "Screenshots"
            has("/dcim/camera/") || has("/dcim/100andro/") -> "Camera"
            has("/bluetooth/") -> "Bluetooth"
            has("/download/") || has("/downloads/") -> "Downloads"
            has("/dcim/") -> "DCIM"
            has("/pictures/") -> "Pictures"
            has("/movies/") -> "Movies"
            has("/android/data/") || has("/android/media/") -> {
                val parts = joined.trim('/').split('/')
                val i = parts.indexOf("data").takeIf { it >= 0 } ?: parts.indexOf("media")
                if (i >= 0 && i + 1 < parts.size) parts[i + 1] else null
            }
            else -> null
        }
    }

    private fun isNormalBucket(bucket: String): Boolean {
        val b = bucket.lowercase()
        val normal = listOf("dcim", "pictures", "movies", "download", "camera", "screenshots")
        return normal.any { b.contains(it) }
    }

    // ───────────────────────── MediaStore ─────────────────────────

    private fun mediaStorePaths(context: Context): Set<String> {
        val out = HashSet<String>()
        fun query(uri: android.net.Uri) {
            runCatching {
                context.contentResolver.query(
                    uri,
                    arrayOf(MediaStore.MediaColumns.DATA),
                    null,
                    null,
                    null,
                )?.use { c ->
                    val col = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATA)
                    while (c.moveToNext()) {
                        c.getString(col)?.let { out.add(it) }
                    }
                }
            }
        }
        query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI)
        query(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
        return out
    }

    private fun mediaStoreVideos(context: Context): List<Pair<String, String>> {
        val out = ArrayList<Pair<String, String>>()
        runCatching {
            context.contentResolver.query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                arrayOf(
                    MediaStore.MediaColumns.DATA,
                    MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                    MediaStore.MediaColumns.RELATIVE_PATH,
                ),
                null,
                null,
                null,
            )?.use { c ->
                val data = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATA)
                val bucketIdx = c.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                val relIdx = c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                while (c.moveToNext()) {
                    val p = c.getString(data) ?: continue
                    val bucket = c.getString(bucketIdx) ?: c.getString(relIdx).orEmpty()
                    out.add(p to bucket)
                }
            }
        }
        return out
    }

    // ───────────────────────── recovery ─────────────────────────

    /**
     * Copies [paths] into the gallery under `Pictures/Secure Recovered`,
     * inserting each as its signature type so the system re-indexes it.
     * Returns the number of files recovered.
     */
    fun recoverBlocking(context: Context, paths: List<String>): Int {
        var ok = 0
        val resolver = context.contentResolver
        for (raw in paths) {
            val src = File(raw)
            if (!src.isFile || !src.canRead()) continue
            val kind = sniff(src) ?: continue
            val isVideo = !MEDIA_IMAGE_SIGS.contains(kind)
            val displayName = recoveryName(src, kind)
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val details = android.content.ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                        put(
                            MediaStore.MediaColumns.RELATIVE_PATH,
                            if (isVideo) Environment.DIRECTORY_MOVIES + "/Secure Recovered"
                            else Environment.DIRECTORY_PICTURES + "/Secure Recovered",
                        )
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    val collection = if (isVideo) {
                        MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    } else {
                        MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    }
                    val uri = resolver.insert(collection, details) ?: return@runCatching
                    resolver.openOutputStream(uri)?.use { out ->
                        src.inputStream().use { it.copyTo(out) }
                    } ?: run {
                        runCatching { resolver.delete(uri, null, null) }
                        return@runCatching
                    }
                    val finish = android.content.ContentValues().apply {
                        put(MediaStore.MediaColumns.IS_PENDING, 0)
                    }
                    resolver.update(uri, finish, null, null)
                    ok++
                } else {
                    val dir = File(
                        Environment.getExternalStoragePublicDirectory(
                            if (isVideo) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES,
                        ),
                        "Secure Recovered",
                    )
                    if (!dir.isDirectory && !dir.mkdirs()) return@runCatching
                    val dest = File(dir, displayName)
                    var n = 0
                    var target = dest
                    while (target.exists()) {
                        n++
                        target = File(dir, recoveryName(src, kind, n))
                    }
                    src.copyTo(target, overwrite = false)
                    MediaScannerConnectionCompat.scan(context, target)
                    ok++
                }
            }
        }
        return ok
    }

    private fun recoveryName(src: File, sig: String, attempt: Int = 0): String {
        val stamp = attempt.takeIf { it > 0 }?.let { " ($it)" }.orEmpty()
        val base = "Secure_${src.name.substringBeforeLast('.').ifBlank { "media" }}$stamp"
        val safe = base.replace(Regex("[^A-Za-z0-9 ._\\-]"), "_").take(80).trim('_', ' ').ifBlank { "media" }
        return "$safe.$sig"
    }

    // ───────────────────────── JSON for the method channel ───────────────────────

    /** Serializes a scan result for Dart. Keys are stable API. */
    fun toJson(items: List<FoundMedia>): JSONObject =
        JSONObject().apply {
            put("items", JSONArray().apply {
                for (m in items) {
                    put(
                        JSONObject().apply {
                            put("path", m.path)
                            put("kind", m.kind)
                            put("signatureExt", m.signatureExt)
                            put("sizeBytes", m.sizeBytes)
                            put("dateModifiedMs", m.dateModifiedMs)
                            put("reason", m.reason)
                            put("sourceApp", m.sourceApp)
                            put("folder", m.folder)
                            put("inMediaStore", m.inMediaStore)
                        },
                    )
                }
            })
        }

    private fun starts(head: ByteArray, prefix: ByteArray): Boolean {
        if (head.size < prefix.size) return false
        for (i in prefix.indices) if (head[i] != prefix[i]) return false
        return true
    }

    private fun startsAt(head: ByteArray, prefix: ByteArray, offset: Int): Boolean {
        if (head.size < offset + prefix.size) return false
        for (i in prefix.indices) if (head[offset + i] != prefix[i]) return false
        return true
    }

    /** Scans a recovered file into the MediaStore on legacy Android. */
    object MediaScannerConnectionCompat {
        fun scan(context: Context, file: File) {
            runCatching {
                android.media.MediaScannerConnection.scanFile(
                    context,
                    arrayOf(file.absolutePath),
                    null,
                    null,
                )
            }
        }
    }
}
