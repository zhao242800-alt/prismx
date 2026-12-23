use crate::core::models::{AppSettings, DownloadTask};
use anyhow::{Context, Result};
use rusqlite::{params, Connection};
use std::path::Path;
use std::sync::Mutex;

pub struct Database {
    conn: Mutex<Connection>,
}

impl Database {
    pub fn open(db_path: &Path) -> Result<Self> {
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent).ok();
        }
        let conn = Connection::open(db_path).context("open sqlite database")?;
        conn.execute_batch(
            r#"
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS tasks (
                id TEXT PRIMARY KEY,
                tweet_id TEXT NOT NULL,
                source_url TEXT NOT NULL,
                author TEXT NOT NULL DEFAULT '',
                text_preview TEXT NOT NULL DEFAULT '',
                media_kind TEXT NOT NULL DEFAULT 'video',
                media_index INTEGER NOT NULL DEFAULT 1,
                media_url TEXT NOT NULL DEFAULT '',
                thumb_url TEXT NOT NULL DEFAULT '',
                local_thumb_path TEXT NOT NULL DEFAULT '',
                file_path TEXT NOT NULL DEFAULT '',
                file_name TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'queued',
                progress REAL NOT NULL DEFAULT 0.0,
                bytes_downloaded INTEGER NOT NULL DEFAULT 0,
                bytes_total INTEGER NOT NULL DEFAULT 0,
                speed_bps INTEGER NOT NULL DEFAULT 0,
                retries INTEGER NOT NULL DEFAULT 0,
                error_message TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_tasks_tweet_id ON tasks(tweet_id);
            CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status);
            CREATE TABLE IF NOT EXISTS settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            "#,
        )
        .context("initialize schema")?;

        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    pub fn upsert_task(&self, task: &DownloadTask) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            r#"
            INSERT INTO tasks (
                id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                created_at, updated_at
            ) VALUES (
                ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13,
                ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21
            )
            ON CONFLICT(id) DO UPDATE SET
                tweet_id = excluded.tweet_id,
                source_url = excluded.source_url,
                author = excluded.author,
                text_preview = excluded.text_preview,
                media_kind = excluded.media_kind,
                media_index = excluded.media_index,
                media_url = excluded.media_url,
                thumb_url = excluded.thumb_url,
                local_thumb_path = excluded.local_thumb_path,
                file_path = excluded.file_path,
                file_name = excluded.file_name,
                status = excluded.status,
                progress = excluded.progress,
                bytes_downloaded = excluded.bytes_downloaded,
                bytes_total = excluded.bytes_total,
                speed_bps = excluded.speed_bps,
                retries = excluded.retries,
                error_message = excluded.error_message,
                updated_at = excluded.updated_at
            "#,
            params![
                task.id,
                task.tweet_id,
                task.source_url,
                task.author,
                task.text_preview,
                task.media_kind,
                task.media_index,
                task.media_url,
                task.thumb_url,
                task.local_thumb_path,
                task.file_path,
                task.file_name,
                task.status,
                task.progress,
                task.bytes_downloaded as i64,
                task.bytes_total as i64,
                task.speed_bps as i64,
                task.retries,
                task.error_message,
                task.created_at,
                task.updated_at,
            ],
        )?;
        Ok(())
    }

    pub fn get_task(&self, id: &str) -> Result<Option<DownloadTask>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                    media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                    progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                    created_at, updated_at
             FROM tasks WHERE id = ?1 LIMIT 1",
        )?;
        let mut rows = stmt.query(params![id])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row_to_task(row)?))
        } else {
            Ok(None)
        }
    }

    pub fn has_completed_tweet(&self, tweet_id: &str) -> Result<Option<DownloadTask>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                    media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                    progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                    created_at, updated_at
             FROM tasks WHERE tweet_id = ?1 AND status = 'completed'
             ORDER BY updated_at DESC LIMIT 1",
        )?;
        let mut rows = stmt.query(params![tweet_id])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row_to_task(row)?))
        } else {
            Ok(None)
        }
    }

    pub fn list_active_tasks(&self) -> Result<Vec<DownloadTask>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                    media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                    progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                    created_at, updated_at
             FROM tasks WHERE status IN ('queued','parsing','downloading','failed','cancelled','skipped')
             ORDER BY created_at DESC",
        )?;
        let rows = stmt.query_map([], row_to_task)?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r?);
        }
        Ok(out)
    }

    pub fn list_history_tasks(&self) -> Result<Vec<DownloadTask>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                    media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                    progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                    created_at, updated_at
             FROM tasks WHERE status = 'completed'
             ORDER BY updated_at DESC",
        )?;
        let rows = stmt.query_map([], row_to_task)?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r?);
        }
        Ok(out)
    }

    pub fn delete_task(&self, id: &str) -> Result<Option<DownloadTask>> {
        let conn = self.conn.lock().unwrap();
        let existing = {
            let mut stmt = conn.prepare(
                "SELECT id, tweet_id, source_url, author, text_preview, media_kind, media_index,
                        media_url, thumb_url, local_thumb_path, file_path, file_name, status,
                        progress, bytes_downloaded, bytes_total, speed_bps, retries, error_message,
                        created_at, updated_at
                 FROM tasks WHERE id = ?1 LIMIT 1",
            )?;
            let mut rows = stmt.query(params![id])?;
            if let Some(row) = rows.next()? {
                Some(row_to_task(row)?)
            } else {
                None
            }
        };
        conn.execute("DELETE FROM tasks WHERE id = ?1", params![id])?;
        Ok(existing)
    }

    pub fn clear_non_running_tasks(&self) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "DELETE FROM tasks WHERE status IN ('failed','cancelled','skipped')",
            [],
        )?;
        Ok(())
    }

    pub fn mark_interrupted_tasks_failed(&self) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        let now = chrono::Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE tasks SET status = 'failed', error_message = '任务已中断，请点击重试', updated_at = ?1
             WHERE status IN ('queued', 'parsing', 'downloading')",
            params![now],
        )?;
        Ok(())
    }

    pub fn load_settings(&self) -> Result<AppSettings> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT value FROM settings WHERE key = 'app_settings' LIMIT 1")?;
        let mut rows = stmt.query([])?;
        if let Some(row) = rows.next()? {
            let json: String = row.get(0)?;
            if let Ok(s) = serde_json::from_str::<AppSettings>(&json) {
                return Ok(s);
            }
        }
        Ok(AppSettings::default())
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<()> {
        let json = serde_json::to_string(settings)?;
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO settings(key, value) VALUES('app_settings', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![json],
        )?;
        Ok(())
    }
}

fn row_to_task(row: &rusqlite::Row<'_>) -> rusqlite::Result<DownloadTask> {
    Ok(DownloadTask {
        id: row.get(0)?,
        tweet_id: row.get(1)?,
        source_url: row.get(2)?,
        author: row.get(3)?,
        text_preview: row.get(4)?,
        media_kind: row.get(5)?,
        media_index: row.get(6)?,
        media_url: row.get(7)?,
        thumb_url: row.get(8)?,
        local_thumb_path: row.get(9)?,
        file_path: row.get(10)?,
        file_name: row.get(11)?,
        status: row.get(12)?,
        progress: row.get(13)?,
        bytes_downloaded: row.get::<_, i64>(14)?.max(0) as u64,
        bytes_total: row.get::<_, i64>(15)?.max(0) as u64,
        speed_bps: row.get::<_, i64>(16)?.max(0) as u64,
        retries: row.get(17)?,
        error_message: row.get(18)?,
        created_at: row.get(19)?,
        updated_at: row.get(20)?,
    })
}
