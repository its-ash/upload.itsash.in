use std::{
    collections::HashSet,
    io::Write,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use anyhow::{Context, Result};
use axum::body::BodyDataStream;
use futures_util::StreamExt;
use image::ImageReader;
use sha2::{Digest, Sha256};
use tokio::io::AsyncWriteExt;
use zip::{CompressionMethod, ZipWriter, write::SimpleFileOptions};

use crate::db::{OrphanedBlob, PhotoItem, now_ms};

static TMP_COUNTER: AtomicU64 = AtomicU64::new(1);

pub struct BlobStore {
    root: PathBuf,
}

pub struct SavedBlobInfo {
    pub size_bytes: i64,
    pub ext: String,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub has_thumb: bool,
}

impl BlobStore {
    pub fn new(root: PathBuf) -> Result<Self> {
        std::fs::create_dir_all(root.join("blobs"))
            .context("failed to create blobs directory")?;
        std::fs::create_dir_all(root.join("thumbs"))
            .context("failed to create thumbs directory")?;
        std::fs::create_dir_all(root.join("tmp"))
            .context("failed to create tmp directory")?;
        Ok(Self { root })
    }

    #[must_use]
    pub fn blob_path(&self, sha256: &str, ext: &str) -> PathBuf {
        let p1 = &sha256[0..2];
        let p2 = &sha256[2..4];
        self.root
            .join("blobs")
            .join(p1)
            .join(p2)
            .join(format!("{sha256}.{ext}"))
    }

    #[must_use]
    pub fn thumb_path(&self, sha256: &str) -> PathBuf {
        let p1 = &sha256[0..2];
        let p2 = &sha256[2..4];
        self.root
            .join("thumbs")
            .join(p1)
            .join(p2)
            .join(format!("{sha256}.jpg"))
    }

    pub async fn receive_and_verify(
        &self,
        expected_sha256: &str,
        file_name: &str,
        mime_type: &str,
        mut stream: BodyDataStream,
    ) -> Result<std::result::Result<SavedBlobInfo, String>> {
        let ext = infer_extension(file_name, mime_type);
        let final_path = self.blob_path(expected_sha256, &ext);
        let thumb_dest = self.thumb_path(expected_sha256);

        let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let tmp_path = self
            .root
            .join("tmp")
            .join(format!("upload_{}_{}_{}.part", now_ms(), std::process::id(), seq));

        let mut file = tokio::fs::File::create(&tmp_path)
            .await
            .context("failed to create temporary upload file")?;

        let mut hasher = Sha256::new();
        let mut total_bytes: i64 = 0;
        const MAX_IMAGE_BYTES: i64 = 150 * 1024 * 1024;

        while let Some(chunk_res) = stream.next().await {
            let chunk = match chunk_res {
                Ok(c) => c,
                Err(e) => {
                    let _ = tokio::fs::remove_file(&tmp_path).await;
                    return Ok(Err(format!("upload stream interrupted: {e}")));
                }
            };
            let len = i64::try_from(chunk.len()).unwrap_or(0);
            total_bytes = total_bytes.saturating_add(len);
            if total_bytes > MAX_IMAGE_BYTES {
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return Ok(Err("image exceeds 150 MB limit".to_owned()));
            }
            hasher.update(&chunk);
            if let Err(e) = file.write_all(&chunk).await {
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return Err(e).context("failed writing chunk to disk");
            }
        }

        if total_bytes == 0 {
            let _ = tokio::fs::remove_file(&tmp_path).await;
            return Ok(Err("empty image body".to_owned()));
        }

        file.flush().await?;
        file.sync_all().await?;
        drop(file);

        let actual_sha256 = hex::encode(hasher.finalize());
        if actual_sha256 != expected_sha256 {
            let _ = tokio::fs::remove_file(&tmp_path).await;
            return Ok(Err(format!(
                "sha256 mismatch: expected {expected_sha256}, computed {actual_sha256}"
            )));
        }

        if let Some(parent) = final_path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        tokio::fs::rename(&tmp_path, &final_path)
            .await
            .context("failed to finalize uploaded blob")?;

        let final_clone = final_path.clone();
        let (width, height, has_thumb) = tokio::task::spawn_blocking(move || {
            generate_thumbnail_sync(&final_clone, &thumb_dest)
        })
        .await
        .unwrap_or((None, None, false));

        Ok(Ok(SavedBlobInfo {
            size_bytes: total_bytes,
            ext,
            width,
            height,
            has_thumb,
        }))
    }

    pub async fn purge_orphans(&self, orphans: &[OrphanedBlob]) {
        for orphan in orphans {
            let blob = self.blob_path(&orphan.sha256, &orphan.ext);
            let thumb = self.thumb_path(&orphan.sha256);
            let _ = tokio::fs::remove_file(blob).await;
            let _ = tokio::fs::remove_file(thumb).await;
        }
    }

    pub async fn build_zip_file(&self, photos: Vec<PhotoItem>) -> Result<PathBuf> {
        let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let zip_path = self
            .root
            .join("tmp")
            .join(format!("export_{}_{}.zip", now_ms(), seq));
        let root_clone = self.root.clone();
        let out_clone = zip_path.clone();

        tokio::task::spawn_blocking(move || -> Result<()> {
            let file = std::fs::File::create(&out_clone)
                .context("failed to create temporary zip archive")?;
            let mut zip = ZipWriter::new(file);
            // Store already-compressed images directly for fast, low-CPU streaming export.
            let opts = SimpleFileOptions::default()
                .compression_method(CompressionMethod::Stored)
                .large_file(true);

            let mut used_names = HashSet::new();
            for p in photos {
                let p1 = &p.sha256[0..2];
                let p2 = &p.sha256[2..4];
                let disk_file = root_clone
                    .join("blobs")
                    .join(p1)
                    .join(p2)
                    .join(format!("{}.{}", p.sha256, p.ext));
                let Ok(mut src) = std::fs::File::open(&disk_file) else {
                    continue;
                };

                let folder = sanitize_zip_segment(&p.bucket_name);
                let base_name = sanitize_zip_segment(&p.file_name);
                let mut entry_name = format!("{folder}/{base_name}");
                if !used_names.insert(entry_name.clone()) {
                    let short = &p.sha256[0..8];
                    entry_name = match base_name.rsplit_once('.') {
                        Some((stem, ext)) => format!("{folder}/{stem}_{short}.{ext}"),
                        None => format!("{folder}/{base_name}_{short}"),
                    };
                    used_names.insert(entry_name.clone());
                }

                zip.start_file(entry_name, opts)?;
                std::io::copy(&mut src, &mut zip)?;
            }

            let mut finished = zip.finish()?;
            finished.flush()?;
            Ok(())
        })
        .await
        .context("zip builder task panicked")??;

        Ok(zip_path)
    }
}

fn generate_thumbnail_sync(src: &Path, thumb_dest: &Path) -> (Option<u32>, Option<u32>, bool) {
    let Ok(reader) = ImageReader::open(src).and_then(ImageReader::with_guessed_format) else {
        return (None, None, false);
    };
    let Ok(img) = reader.decode() else {
        return (None, None, false);
    };
    let w = img.width();
    let h = img.height();
    let thumb = img.thumbnail(420, 420);
    if let Some(parent) = thumb_dest.parent()
        && std::fs::create_dir_all(parent).is_err()
    {
        return (Some(w), Some(h), false);
    }
    let ok = thumb
        .save_with_format(thumb_dest, image::ImageFormat::Jpeg)
        .is_ok();
    (Some(w), Some(h), ok)
}

#[must_use]
pub fn infer_extension(file_name: &str, mime_type: &str) -> String {
    if let Some((_, ext)) = file_name.rsplit_once('.') {
        let clean: String = ext
            .trim()
            .to_ascii_lowercase()
            .chars()
            .filter(char::is_ascii_alphanumeric)
            .take(8)
            .collect();
        if matches!(
            clean.as_str(),
            "jpg" | "jpeg" | "png" | "webp" | "heic" | "heif" | "gif" | "bmp" | "avif" | "dng" | "raw"
        ) {
            return if clean == "jpeg" { "jpg".to_owned() } else { clean };
        }
    }

    match mime_type.trim().to_ascii_lowercase().as_str() {
        "image/png" => "png",
        "image/webp" => "webp",
        "image/heic" => "heic",
        "image/heif" => "heif",
        "image/gif" => "gif",
        "image/bmp" => "bmp",
        "image/avif" => "avif",
        "image/x-adobe-dng" => "dng",
        _ => "jpg",
    }
    .to_owned()
}

fn sanitize_zip_segment(s: &str) -> String {
    let cleaned: String = s
        .trim()
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') {
                '_'
            } else {
                c
            }
        })
        .take(140)
        .collect();
    if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
        "Photos".to_owned()
    } else {
        cleaned
    }
}
