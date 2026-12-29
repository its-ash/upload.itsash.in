use std::{
    path::Path,
    sync::Mutex,
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};

pub struct Database {
    conn: Mutex<Connection>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct DeviceMeta {
    pub device_id: String,
    pub device_name: String,
    pub model: String,
    pub android_version: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct CheckItem {
    pub sha256: String,
    pub file_name: String,
    pub bucket_name: String,
    pub relative_path: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub taken_at: i64,
}

#[derive(Debug, Serialize)]
pub struct CheckResult {
    pub missing: Vec<String>,
    pub linked: usize,
    pub skipped: usize,
}

#[derive(Debug, Clone)]
pub struct UploadedPhotoRecord {
    pub device: DeviceMeta,
    pub sha256: String,
    pub ext: String,
    pub file_name: String,
    pub bucket_name: String,
    pub relative_path: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub has_thumb: bool,
    pub taken_at: i64,
}

#[derive(Debug, Serialize)]
pub struct DeviceSummary {
    pub id: String,
    pub name: String,
    pub model: String,
    pub android_version: String,
    pub first_seen_at: i64,
    pub last_sync_at: i64,
    pub photo_count: i64,
    pub total_bytes: i64,
}

#[derive(Debug, Serialize)]
pub struct AdminOverview {
    pub unique_blobs: i64,
    pub unique_bytes: i64,
    pub logical_photos: i64,
    pub logical_bytes: i64,
    pub saved_bytes: i64,
    pub devices: Vec<DeviceSummary>,
}

#[derive(Debug, Serialize)]
pub struct BucketCount {
    pub bucket_name: String,
    pub count: i64,
}

#[derive(Debug, Clone, Serialize)]
pub struct PhotoItem {
    pub id: i64,
    pub sha256: String,
    pub ext: String,
    pub file_name: String,
    pub bucket_name: String,
    pub relative_path: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub has_thumb: bool,
    pub taken_at: i64,
    pub uploaded_at: i64,
}

#[derive(Debug, Serialize)]
pub struct DevicePhotosPage {
    pub device: DeviceSummary,
    pub buckets: Vec<BucketCount>,
    pub photos: Vec<PhotoItem>,
    pub next_cursor: Option<String>,
}

#[derive(Debug, Clone)]
pub struct BlobRecord {
    pub sha256: String,
    pub ext: String,
    pub mime_type: String,
    pub has_thumb: bool,
}

#[derive(Debug)]
pub struct OrphanedBlob {
    pub sha256: String,
    pub ext: String,
}

#[must_use]
pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

#[must_use]
pub fn is_valid_sha256(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

impl Database {
    pub fn open(path: &Path) -> Result<Self> {
        let conn = Connection::open(path)
            .with_context(|| format!("failed to open sqlite db at {}", path.display()))?;
        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             PRAGMA foreign_keys = ON;
             PRAGMA busy_timeout = 5000;

             CREATE TABLE IF NOT EXISTS devices (
                 id TEXT PRIMARY KEY,
                 name TEXT NOT NULL,
                 model TEXT NOT NULL,
                 android_version TEXT NOT NULL,
                 name_customized INTEGER NOT NULL DEFAULT 0,
                 first_seen_at INTEGER NOT NULL,
                 last_sync_at INTEGER NOT NULL
             );

             CREATE TABLE IF NOT EXISTS blobs (
                 sha256 TEXT PRIMARY KEY,
                 ext TEXT NOT NULL,
                 mime_type TEXT NOT NULL,
                 size_bytes INTEGER NOT NULL,
                 width INTEGER,
                 height INTEGER,
                 has_thumb INTEGER NOT NULL DEFAULT 0,
                 created_at INTEGER NOT NULL
             );

             CREATE TABLE IF NOT EXISTS device_photos (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
                 sha256 TEXT NOT NULL,
                 file_name TEXT NOT NULL,
                 bucket_name TEXT NOT NULL,
                 relative_path TEXT NOT NULL,
                 mime_type TEXT NOT NULL,
                 size_bytes INTEGER NOT NULL,
                 taken_at INTEGER NOT NULL,
                 uploaded_at INTEGER NOT NULL,
                 deleted_at INTEGER,
                 UNIQUE(device_id, sha256)
             );

             CREATE INDEX IF NOT EXISTS idx_device_photos_active
                 ON device_photos(device_id, deleted_at, taken_at DESC, id DESC);
             CREATE INDEX IF NOT EXISTS idx_device_photos_sha256
                 ON device_photos(sha256, deleted_at);
             CREATE INDEX IF NOT EXISTS idx_device_photos_bucket
                 ON device_photos(device_id, deleted_at, bucket_name);",
        )
        .context("failed to initialize database schema")?;

        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    fn lock_conn(&self) -> Result<std::sync::MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| anyhow::anyhow!("database mutex poisoned"))
    }

    fn upsert_device_tx(conn: &Connection, dev: &DeviceMeta, ts: i64) -> Result<()> {
        let clean_name = if dev.device_name.trim().is_empty() {
            if dev.model.trim().is_empty() {
                "Android Phone"
            } else {
                dev.model.trim()
            }
        } else {
            dev.device_name.trim()
        };

        conn.execute(
            "INSERT INTO devices (id, name, model, android_version, name_customized, first_seen_at, last_sync_at)
             VALUES (?1, ?2, ?3, ?4, 0, ?5, ?5)
             ON CONFLICT(id) DO UPDATE SET
                 name = CASE WHEN devices.name_customized = 1 THEN devices.name ELSE excluded.name END,
                 model = excluded.model,
                 android_version = excluded.android_version,
                 last_sync_at = excluded.last_sync_at",
            params![
                dev.device_id.trim(),
                clean_name,
                dev.model.trim(),
                dev.android_version.trim(),
                ts
            ],
        )?;
        Ok(())
    }

    pub fn ping_device(&self, dev: &DeviceMeta) -> Result<(i64, i64)> {
        let conn = self.lock_conn()?;
        let ts = now_ms();
        Self::upsert_device_tx(&conn, dev, ts)?;
        let (count, bytes): (i64, i64) = conn.query_row(
            "SELECT COUNT(*), COALESCE(SUM(size_bytes), 0)
             FROM device_photos
             WHERE device_id = ?1 AND deleted_at IS NULL",
            params![dev.device_id.trim()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        Ok((count, bytes))
    }

    pub fn check_and_link_batch(
        &self,
        dev: &DeviceMeta,
        items: &[CheckItem],
    ) -> Result<CheckResult> {
        let mut conn = self.lock_conn()?;
        let tx = conn.transaction()?;
        let ts = now_ms();
        Self::upsert_device_tx(&tx, dev, ts)?;

        let mut missing = Vec::new();
        let mut linked = 0usize;
        let mut skipped = 0usize;

        {
            let mut stmt_existing_map = tx.prepare_cached(
                "SELECT deleted_at FROM device_photos WHERE device_id = ?1 AND sha256 = ?2",
            )?;
            let mut stmt_blob_exists =
                tx.prepare_cached("SELECT 1 FROM blobs WHERE sha256 = ?1")?;
            let mut stmt_insert_link = tx.prepare_cached(
                "INSERT INTO device_photos (
                     device_id, sha256, file_name, bucket_name, relative_path,
                     mime_type, size_bytes, taken_at, uploaded_at, deleted_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL)
                 ON CONFLICT(device_id, sha256) DO NOTHING",
            )?;

            for item in items {
                let hash = item.sha256.trim().to_ascii_lowercase();
                if !is_valid_sha256(&hash) {
                    continue;
                }

                let mapped: Option<Option<i64>> = stmt_existing_map
                    .query_row(params![dev.device_id.trim(), &hash], |r| r.get(0))
                    .optional()?;

                if let Some(deleted_at) = mapped {
                    if deleted_at.is_some() {
                        // Tombstoned on server by admin: do not re-upload automatically.
                        skipped += 1;
                        continue;
                    }
                    let has_blob: Option<i32> = stmt_blob_exists
                        .query_row(params![&hash], |r| r.get(0))
                        .optional()?;
                    if has_blob.is_some() {
                        skipped += 1;
                        continue;
                    }
                }

                let blob_present: Option<i32> = stmt_blob_exists
                    .query_row(params![&hash], |r| r.get(0))
                    .optional()?;

                if blob_present.is_some() {
                    let taken = if item.taken_at > 0 { item.taken_at } else { ts };
                    let bucket = if item.bucket_name.trim().is_empty() {
                        "Photos"
                    } else {
                        item.bucket_name.trim()
                    };
                    stmt_insert_link.execute(params![
                        dev.device_id.trim(),
                        &hash,
                        sanitize_file_name(&item.file_name),
                        bucket,
                        item.relative_path.trim(),
                        sanitize_mime(&item.mime_type),
                        item.size_bytes.max(0),
                        taken,
                        ts,
                    ])?;
                    linked += 1;
                } else {
                    missing.push(hash);
                }
            }
        }

        tx.commit()?;
        // Deduplicate missing hashes within the same batch
        missing.sort_unstable();
        missing.dedup();

        Ok(CheckResult {
            missing,
            linked,
            skipped,
        })
    }

    pub fn record_uploaded_photo(&self, rec: &UploadedPhotoRecord) -> Result<()> {
        let mut conn = self.lock_conn()?;
        let tx = conn.transaction()?;
        let ts = now_ms();
        Self::upsert_device_tx(&tx, &rec.device, ts)?;

        tx.execute(
            "INSERT INTO blobs (sha256, ext, mime_type, size_bytes, width, height, has_thumb, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT(sha256) DO UPDATE SET
                 width = COALESCE(blobs.width, excluded.width),
                 height = COALESCE(blobs.height, excluded.height),
                 has_thumb = CASE WHEN blobs.has_thumb = 1 THEN 1 ELSE excluded.has_thumb END",
            params![
                &rec.sha256,
                &rec.ext,
                sanitize_mime(&rec.mime_type),
                rec.size_bytes.max(0),
                rec.width.map(i64::from),
                rec.height.map(i64::from),
                i32::from(rec.has_thumb),
                ts,
            ],
        )?;

        let taken = if rec.taken_at > 0 { rec.taken_at } else { ts };
        let bucket = if rec.bucket_name.trim().is_empty() {
            "Photos"
        } else {
            rec.bucket_name.trim()
        };

        tx.execute(
            "INSERT INTO device_photos (
                 device_id, sha256, file_name, bucket_name, relative_path,
                 mime_type, size_bytes, taken_at, uploaded_at, deleted_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL)
             ON CONFLICT(device_id, sha256) DO UPDATE SET
                 file_name = excluded.file_name,
                 bucket_name = excluded.bucket_name,
                 relative_path = excluded.relative_path,
                 mime_type = excluded.mime_type,
                 size_bytes = excluded.size_bytes,
                 taken_at = excluded.taken_at,
                 uploaded_at = excluded.uploaded_at,
                 deleted_at = NULL",
            params![
                rec.device.device_id.trim(),
                &rec.sha256,
                sanitize_file_name(&rec.file_name),
                bucket,
                rec.relative_path.trim(),
                sanitize_mime(&rec.mime_type),
                rec.size_bytes.max(0),
                taken,
                ts,
            ],
        )?;

        tx.commit()?;
        Ok(())
    }

    pub fn get_blob(&self, sha256: &str) -> Result<Option<BlobRecord>> {
        let conn = self.lock_conn()?;
        let row = conn
            .query_row(
                "SELECT sha256, ext, mime_type, has_thumb FROM blobs WHERE sha256 = ?1",
                params![sha256],
                |r| {
                    Ok(BlobRecord {
                        sha256: r.get(0)?,
                        ext: r.get(1)?,
                        mime_type: r.get(2)?,
                        has_thumb: r.get::<_, i32>(3)? != 0,
                    })
                },
            )
            .optional()?;
        Ok(row)
    }

    pub fn get_overview(&self) -> Result<AdminOverview> {
        let conn = self.lock_conn()?;
        let (unique_blobs, unique_bytes): (i64, i64) = conn.query_row(
            "SELECT COUNT(*), COALESCE(SUM(size_bytes), 0) FROM blobs",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;

        let (logical_photos, logical_bytes): (i64, i64) = conn.query_row(
            "SELECT COUNT(*), COALESCE(SUM(size_bytes), 0) FROM device_photos WHERE deleted_at IS NULL",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;

        let mut stmt = conn.prepare(
            "SELECT d.id, d.name, d.model, d.android_version, d.first_seen_at, d.last_sync_at,
                    COUNT(dp.id) AS photo_count,
                    COALESCE(SUM(dp.size_bytes), 0) AS total_bytes
             FROM devices d
             LEFT JOIN device_photos dp ON dp.device_id = d.id AND dp.deleted_at IS NULL
             GROUP BY d.id
             ORDER BY d.last_sync_at DESC, d.name ASC",
        )?;

        let devices = stmt
            .query_map([], |r| {
                Ok(DeviceSummary {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    model: r.get(2)?,
                    android_version: r.get(3)?,
                    first_seen_at: r.get(4)?,
                    last_sync_at: r.get(5)?,
                    photo_count: r.get(6)?,
                    total_bytes: r.get(7)?,
                })
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let saved_bytes = (logical_bytes - unique_bytes).max(0);
        Ok(AdminOverview {
            unique_blobs,
            unique_bytes,
            logical_photos,
            logical_bytes,
            saved_bytes,
            devices,
        })
    }

    pub fn get_device_summary(conn: &Connection, device_id: &str) -> Result<Option<DeviceSummary>> {
        let dev = conn
            .query_row(
                "SELECT d.id, d.name, d.model, d.android_version, d.first_seen_at, d.last_sync_at,
                        COUNT(dp.id) AS photo_count,
                        COALESCE(SUM(dp.size_bytes), 0) AS total_bytes
                 FROM devices d
                 LEFT JOIN device_photos dp ON dp.device_id = d.id AND dp.deleted_at IS NULL
                 WHERE d.id = ?1
                 GROUP BY d.id",
                params![device_id],
                |r| {
                    Ok(DeviceSummary {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        model: r.get(2)?,
                        android_version: r.get(3)?,
                        first_seen_at: r.get(4)?,
                        last_sync_at: r.get(5)?,
                        photo_count: r.get(6)?,
                        total_bytes: r.get(7)?,
                    })
                },
            )
            .optional()?;
        Ok(dev)
    }

    pub fn list_device_photos(
        &self,
        device_id: &str,
        bucket: Option<&str>,
        search: Option<&str>,
        cursor: Option<(i64, i64)>,
        limit: usize,
    ) -> Result<Option<DevicePhotosPage>> {
        let conn = self.lock_conn()?;
        let Some(device) = Self::get_device_summary(&conn, device_id)? else {
            return Ok(None);
        };

        let mut b_stmt = conn.prepare(
            "SELECT bucket_name, COUNT(*)
             FROM device_photos
             WHERE device_id = ?1 AND deleted_at IS NULL
             GROUP BY bucket_name
             ORDER BY COUNT(*) DESC, bucket_name ASC",
        )?;
        let buckets = b_stmt
            .query_map(params![device_id], |r| {
                Ok(BucketCount {
                    bucket_name: r.get(0)?,
                    count: r.get(1)?,
                })
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let capped_limit = limit.clamp(1, 300);
        let fetch_limit = i64::try_from(capped_limit + 1).unwrap_or(121);
        let bucket_filter = bucket.map(str::trim).filter(|s| !s.is_empty()).unwrap_or("");
        let search_filter = search
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| format!("%{}%", s.to_lowercase()))
            .unwrap_or_default();
        let (cursor_taken, cursor_id) = cursor.unwrap_or((i64::MAX, i64::MAX));

        let mut p_stmt = conn.prepare(
            "SELECT dp.id, dp.sha256, COALESCE(b.ext, 'jpg'), dp.file_name, dp.bucket_name,
                    dp.relative_path, dp.mime_type, dp.size_bytes, b.width, b.height,
                    COALESCE(b.has_thumb, 0), dp.taken_at, dp.uploaded_at
             FROM device_photos dp
             LEFT JOIN blobs b ON b.sha256 = dp.sha256
             WHERE dp.device_id = ?1
               AND dp.deleted_at IS NULL
               AND (?2 = '' OR dp.bucket_name = ?2)
               AND (?3 = '' OR LOWER(dp.file_name) LIKE ?3 OR LOWER(dp.bucket_name) LIKE ?3)
               AND (dp.taken_at < ?4 OR (dp.taken_at = ?4 AND dp.id < ?5))
             ORDER BY dp.taken_at DESC, dp.id DESC
             LIMIT ?6",
        )?;

        let mut photos = p_stmt
            .query_map(
                params![
                    device_id,
                    bucket_filter,
                    search_filter,
                    cursor_taken,
                    cursor_id,
                    fetch_limit
                ],
                |r| {
                    Ok(PhotoItem {
                        id: r.get(0)?,
                        sha256: r.get(1)?,
                        ext: r.get(2)?,
                        file_name: r.get(3)?,
                        bucket_name: r.get(4)?,
                        relative_path: r.get(5)?,
                        mime_type: r.get(6)?,
                        size_bytes: r.get(7)?,
                        width: r.get(8)?,
                        height: r.get(9)?,
                        has_thumb: r.get::<_, i32>(10)? != 0,
                        taken_at: r.get(11)?,
                        uploaded_at: r.get(12)?,
                    })
                },
            )?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let next_cursor = if photos.len() > capped_limit {
            photos.truncate(capped_limit);
            photos.last().map(|last| format!("{}:{}", last.taken_at, last.id))
        } else {
            None
        };

        Ok(Some(DevicePhotosPage {
            device,
            buckets,
            photos,
            next_cursor,
        }))
    }

    pub fn list_photos_for_archive(
        &self,
        device_id: &str,
        selected_hashes: Option<&[String]>,
        bucket: Option<&str>,
    ) -> Result<Option<(String, Vec<PhotoItem>)>> {
        let conn = self.lock_conn()?;
        let Some(dev) = Self::get_device_summary(&conn, device_id)? else {
            return Ok(None);
        };

        let bucket_filter = bucket.map(str::trim).filter(|s| !s.is_empty()).unwrap_or("");
        let mut stmt = conn.prepare(
            "SELECT dp.id, dp.sha256, COALESCE(b.ext, 'jpg'), dp.file_name, dp.bucket_name,
                    dp.relative_path, dp.mime_type, dp.size_bytes, b.width, b.height,
                    COALESCE(b.has_thumb, 0), dp.taken_at, dp.uploaded_at
             FROM device_photos dp
             INNER JOIN blobs b ON b.sha256 = dp.sha256
             WHERE dp.device_id = ?1
               AND dp.deleted_at IS NULL
               AND (?2 = '' OR dp.bucket_name = ?2)
             ORDER BY dp.taken_at DESC, dp.id DESC",
        )?;

        let all_rows = stmt
            .query_map(params![device_id, bucket_filter], |r| {
                Ok(PhotoItem {
                    id: r.get(0)?,
                    sha256: r.get(1)?,
                    ext: r.get(2)?,
                    file_name: r.get(3)?,
                    bucket_name: r.get(4)?,
                    relative_path: r.get(5)?,
                    mime_type: r.get(6)?,
                    size_bytes: r.get(7)?,
                    width: r.get(8)?,
                    height: r.get(9)?,
                    has_thumb: r.get::<_, i32>(10)? != 0,
                    taken_at: r.get(11)?,
                    uploaded_at: r.get(12)?,
                })
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let filtered = if let Some(sel) = selected_hashes
            && !sel.is_empty()
        {
            let set: std::collections::HashSet<&str> = sel.iter().map(String::as_str).collect();
            all_rows
                .into_iter()
                .filter(|p| set.contains(p.sha256.as_str()))
                .collect()
        } else {
            all_rows
        };

        Ok(Some((dev.name, filtered)))
    }

    pub fn rename_device(&self, device_id: &str, new_name: &str) -> Result<bool> {
        let trimmed = new_name.trim();
        if trimmed.is_empty() {
            anyhow::bail!("device name cannot be empty");
        }
        let conn = self.lock_conn()?;
        let changed = conn.execute(
            "UPDATE devices SET name = ?1, name_customized = 1 WHERE id = ?2",
            params![trimmed, device_id],
        )?;
        Ok(changed > 0)
    }

    pub fn delete_device_photos(
        &self,
        device_id: &str,
        hashes: &[String],
        allow_reupload: bool,
    ) -> Result<(usize, Vec<OrphanedBlob>)> {
        let mut conn = self.lock_conn()?;
        let tx = conn.transaction()?;
        let ts = now_ms();
        let mut affected = 0usize;
        let mut candidate_hashes = Vec::new();

        for raw_hash in hashes {
            let h = raw_hash.trim().to_ascii_lowercase();
            if !is_valid_sha256(&h) {
                continue;
            }
            let n = if allow_reupload {
                tx.execute(
                    "DELETE FROM device_photos WHERE device_id = ?1 AND sha256 = ?2",
                    params![device_id, &h],
                )?
            } else {
                tx.execute(
                    "UPDATE device_photos SET deleted_at = ?3
                     WHERE device_id = ?1 AND sha256 = ?2 AND deleted_at IS NULL",
                    params![device_id, &h, ts],
                )?
            };
            if n > 0 {
                affected += n;
                candidate_hashes.push(h);
            }
        }

        let orphans = Self::collect_and_delete_orphan_blobs_tx(&tx, &candidate_hashes)?;
        tx.commit()?;
        Ok((affected, orphans))
    }

    pub fn delete_device(&self, device_id: &str) -> Result<(bool, Vec<OrphanedBlob>)> {
        let mut conn = self.lock_conn()?;
        let tx = conn.transaction()?;

        let hashes: Vec<String> = {
            let mut stmt =
                tx.prepare("SELECT DISTINCT sha256 FROM device_photos WHERE device_id = ?1")?;
            stmt.query_map(params![device_id], |r| r.get::<_, String>(0))?
                .collect::<std::result::Result<Vec<_>, _>>()?
        };

        let deleted = tx.execute("DELETE FROM devices WHERE id = ?1", params![device_id])?;
        if deleted == 0 {
            return Ok((false, Vec::new()));
        }

        let orphans = Self::collect_and_delete_orphan_blobs_tx(&tx, &hashes)?;
        tx.commit()?;
        Ok((true, orphans))
    }

    fn collect_and_delete_orphan_blobs_tx(
        tx: &Connection,
        candidate_hashes: &[String],
    ) -> Result<Vec<OrphanedBlob>> {
        let mut orphans = Vec::new();
        let mut stmt_ref_count = tx.prepare_cached(
            "SELECT COUNT(*) FROM device_photos WHERE sha256 = ?1 AND deleted_at IS NULL",
        )?;
        let mut stmt_get_ext =
            tx.prepare_cached("SELECT ext FROM blobs WHERE sha256 = ?1")?;
        let mut stmt_del_blob =
            tx.prepare_cached("DELETE FROM blobs WHERE sha256 = ?1")?;

        for h in candidate_hashes {
            let active_refs: i64 = stmt_ref_count.query_row(params![h], |r| r.get(0))?;
            if active_refs == 0
                && let Some(ext) = stmt_get_ext
                    .query_row(params![h], |r| r.get::<_, String>(0))
                    .optional()?
            {
                stmt_del_blob.execute(params![h])?;
                orphans.push(OrphanedBlob {
                    sha256: h.clone(),
                    ext,
                });
            }
        }
        Ok(orphans)
    }
}

#[must_use]
pub fn sanitize_file_name(raw: &str) -> String {
    let base = raw
        .trim()
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("photo.jpg")
        .chars()
        .filter(|c| !c.is_control() && *c != '"' && *c != '\'')
        .take(180)
        .collect::<String>();
    if base.is_empty() {
        "photo.jpg".to_owned()
    } else {
        base
    }
}

#[must_use]
pub fn sanitize_mime(raw: &str) -> String {
    let m = raw.trim().to_ascii_lowercase();
    if m.starts_with("image/") && m.len() <= 64 {
        m
    } else {
        "image/jpeg".to_owned()
    }
}
