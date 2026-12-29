package com.itsash.secure

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

data class CachedMediaEntry(
    val mediaId: Long,
    val sizeBytes: Long,
    val dateModified: Long,
    val sha256: String,
    val serverSynced: Boolean,
)

class SyncDb(context: Context) :
    SQLiteOpenHelper(context.applicationContext, "secure_sync.db", null, 1) {

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.enableWriteAheadLogging()
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS synced_media (
                media_id INTEGER PRIMARY KEY,
                size_bytes INTEGER NOT NULL,
                date_modified INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                server_synced INTEGER NOT NULL DEFAULT 0,
                synced_at INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_synced_sha256 ON synced_media(sha256)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

    fun loadAll(): Map<Long, CachedMediaEntry> {
        val out = HashMap<Long, CachedMediaEntry>()
        readableDatabase.rawQuery(
            "SELECT media_id, size_bytes, date_modified, sha256, server_synced FROM synced_media",
            null,
        ).use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                out[id] = CachedMediaEntry(
                    mediaId = id,
                    sizeBytes = c.getLong(1),
                    dateModified = c.getLong(2),
                    sha256 = c.getString(3),
                    serverSynced = c.getInt(4) != 0,
                )
            }
        }
        return out
    }

    fun upsertHashed(mediaId: Long, sizeBytes: Long, dateModified: Long, sha256: String) {
        val cv = ContentValues().apply {
            put("media_id", mediaId)
            put("size_bytes", sizeBytes)
            put("date_modified", dateModified)
            put("sha256", sha256)
            put("server_synced", 0)
            put("synced_at", 0L)
        }
        writableDatabase.insertWithOnConflict(
            "synced_media",
            null,
            cv,
            SQLiteDatabase.CONFLICT_REPLACE,
        )
    }

    fun markHashesSynced(hashes: Collection<String>) {
        if (hashes.isEmpty()) return
        val now = System.currentTimeMillis()
        val db = writableDatabase
        db.beginTransaction()
        try {
            val cv = ContentValues().apply {
                put("server_synced", 1)
                put("synced_at", now)
            }
            for (h in hashes) {
                db.update("synced_media", cv, "sha256 = ?", arrayOf(h))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun pruneRemovedMedia(activeIds: Set<Long>) {
        val db = writableDatabase
        val toRemove = ArrayList<Long>()
        db.rawQuery("SELECT media_id FROM synced_media", null).use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                if (!activeIds.contains(id)) toRemove.add(id)
            }
        }
        if (toRemove.isEmpty()) return
        db.beginTransaction()
        try {
            for (id in toRemove) {
                db.delete("synced_media", "media_id = ?", arrayOf(id.toString()))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun countSynced(): Int {
        readableDatabase.rawQuery(
            "SELECT COUNT(*) FROM synced_media WHERE server_synced = 1",
            null,
        ).use { c ->
            return if (c.moveToFirst()) c.getInt(0) else 0
        }
    }
}
