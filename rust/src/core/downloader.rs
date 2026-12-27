use crate::core::db::Database;
use crate::core::douyin;
use crate::core::models::{now_millis, AppSettings, DownloadTask, MediaKind, TaskEvent, TaskStatus};
use crate::core::parser::{
    extract_content_id, extract_supported_url, resolve_and_parse, Platform,
};
use anyhow::{anyhow, Result};
use futures_util::StreamExt;
use reqwest::{Client, Proxy};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::{Duration, Instant};
use tokio::io::AsyncWriteExt;
use tokio::runtime::Runtime;
use tokio::sync::{broadcast, watch, Notify};
use uuid::Uuid;

pub type NativeEventListener = Box<dyn Fn(TaskEvent) + Send + Sync + 'static>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StopSignal {
    None,
    Pause,
    Cancel,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StreamOutcome {
    Completed,
    Paused,
    Cancelled,
}

static CORE_INSTANCE: OnceLock<Arc<AppCore>> = OnceLock::new();

pub struct AppCore {
    runtime: Runtime,
    pub db: Arc<Database>,
    pub data_dir: PathBuf,
    pub movies_dir: PathBuf,
    pub pictures_dir: PathBuf,
    event_tx: broadcast::Sender<TaskEvent>,
    native_listener: RwLock<Option<NativeEventListener>>,
    cancel_tokens: Mutex<HashMap<String, watch::Sender<StopSignal>>>,
    client_cache: Mutex<Option<(String, Client)>>,
    direct_client_cache: Mutex<Option<Client>>,
    no_redirect_client_cache: Mutex<Option<(String, Client)>>,
    running_count: Mutex<usize>,
    slot_notify: Notify,
}

impl AppCore {
    pub fn init(data_dir: String, movies_dir: String, pictures_dir: String) -> Result<Arc<AppCore>> {
        if let Some(existing) = CORE_INSTANCE.get() {
            return Ok(existing.clone());
        }

        let data_path = PathBuf::from(&data_dir);
        let movies_path = PathBuf::from(&movies_dir);
        let pictures_path = PathBuf::from(&pictures_dir);
        std::fs::create_dir_all(&data_path).ok();
        std::fs::create_dir_all(data_path.join("thumbs")).ok();
        let db_path = data_path.join("prismx.db");
        let db = Arc::new(Database::open(&db_path)?);
        db.mark_interrupted_tasks_failed().ok();

        // Clean up stale staging artifacts while preserving paused resume caches
        // and any completed files still referencing staging/.
        let staging_dir = data_path.join("staging");
        let staging_prefix = staging_dir.to_string_lossy().to_string();
        let mut keep_staging_ids: HashSet<String> = HashSet::new();
        if let Ok(active) = db.list_active_tasks() {
            for t in active {
                if t.status == TaskStatus::Paused.as_str() {
                    keep_staging_ids.insert(t.id);
                }
            }
        }
        if let Ok(history) = db.list_history_tasks() {
            for t in history {
                if !staging_prefix.is_empty() && t.file_path.starts_with(&staging_prefix) {
                    keep_staging_ids.insert(t.id);
                }
            }
        }
        if let Ok(entries) = std::fs::read_dir(&staging_dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.is_dir() {
                    let keep = path
                        .file_name()
                        .and_then(|s| s.to_str())
                        .map(|name| keep_staging_ids.contains(name))
                        .unwrap_or(false);
                    if !keep {
                        std::fs::remove_dir_all(path).ok();
                    }
                } else if path.extension().and_then(|s| s.to_str()) == Some("part") {
                    std::fs::remove_file(path).ok();
                }
            }
        }

        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .enable_all()
            .build()?;
        let (event_tx, _) = broadcast::channel(256);

        let core = Arc::new(Self {
            runtime,
            db,
            data_dir: data_path,
            movies_dir: movies_path,
            pictures_dir: pictures_path,
            event_tx,
            native_listener: RwLock::new(None),
            cancel_tokens: Mutex::new(HashMap::new()),
            client_cache: Mutex::new(None),
            direct_client_cache: Mutex::new(None),
            no_redirect_client_cache: Mutex::new(None),
            running_count: Mutex::new(0),
            slot_notify: Notify::new(),
        });

        let _ = CORE_INSTANCE.set(core.clone());
        Ok(CORE_INSTANCE.get().unwrap().clone())
    }

    pub fn global() -> Option<Arc<AppCore>> {
        CORE_INSTANCE.get().cloned()
    }

    pub fn set_native_listener(&self, listener: NativeEventListener) {
        let mut guard = self.native_listener.write().unwrap();
        *guard = Some(listener);
    }

    pub fn subscribe(&self) -> broadcast::Receiver<TaskEvent> {
        self.event_tx.subscribe()
    }

    fn emit(&self, event: TaskEvent) {
        let _ = self.event_tx.send(event.clone());
        if let Some(listener) = self.native_listener.read().unwrap().as_ref() {
            listener(event);
        }
    }

    pub fn sync_active_tasks_to_native(&self) {
        let Ok(tasks) = self.db.list_active_tasks() else {
            return;
        };
        let guard = self.native_listener.read().unwrap();
        let Some(listener) = guard.as_ref() else {
            return;
        };
        for task in tasks {
            let status = TaskStatus::from_db(&task.status);
            if !matches!(
                status,
                TaskStatus::Queued
                    | TaskStatus::Parsing
                    | TaskStatus::Downloading
                    | TaskStatus::Paused
            ) {
                continue;
            }
            let title = match status {
                TaskStatus::Paused => {
                    if task.author.is_empty() {
                        "已暂停下载".to_string()
                    } else {
                        format!("@{} 已暂停", task.author)
                    }
                }
                TaskStatus::Parsing => {
                    format!(
                        "正在解析 {} 链接",
                        detect_task_platform(&task).label()
                    )
                }
                TaskStatus::Downloading => {
                    if task.author.is_empty() {
                        "正在下载".to_string()
                    } else {
                        format!("@{} 下载中", task.author)
                    }
                }
                _ => {
                    if task.author.is_empty() {
                        "已加入下载队列".to_string()
                    } else {
                        format!("@{} 已加入队列", task.author)
                    }
                }
            };
            let message = if !task.file_name.is_empty() {
                task.file_name.clone()
            } else {
                task.source_url.clone()
            };
            listener(TaskEvent {
                task_id: task.id,
                status: task.status,
                progress: task.progress,
                bytes_downloaded: task.bytes_downloaded,
                bytes_total: task.bytes_total,
                speed_bps: task.speed_bps,
                title,
                message,
                file_path: String::new(),
                media_kind: task.media_kind,
                should_scan_media: false,
            });
        }
    }

    fn get_client(&self, settings: &AppSettings) -> Result<Client> {
        let proxy_key = Self::normalize_proxy_key(&settings.proxy_url);
        if let Some((cached_key, client)) = self.client_cache.lock().unwrap().as_ref() {
            if cached_key == &proxy_key {
                return Ok(client.clone());
            }
        }
        let mut builder = Client::builder()
            .referer(false)
            .read_timeout(Duration::from_secs(45))
            .connect_timeout(Duration::from_secs(20))
            .user_agent("Mozilla/5.0 (Linux; Android 14) PrismX/1.0");

        if !proxy_key.is_empty() {
            let proxy = Proxy::all(&proxy_key)
                .map_err(|e| anyhow!("代理地址格式无效 ({proxy_key}): {e}"))?;
            builder = builder.proxy(proxy);
        }
        let client = builder.build()?;
        *self.client_cache.lock().unwrap() = Some((proxy_key, client.clone()));
        Ok(client)
    }

    fn get_direct_client(&self) -> Result<Client> {
        if let Some(client) = self.direct_client_cache.lock().unwrap().as_ref() {
            return Ok(client.clone());
        }
        let client = Client::builder()
            .no_proxy()
            .referer(false)
            .read_timeout(Duration::from_secs(45))
            .connect_timeout(Duration::from_secs(20))
            .user_agent(douyin::MOBILE_SAFARI_UA)
            .build()?;
        *self.direct_client_cache.lock().unwrap() = Some(client.clone());
        Ok(client)
    }

    fn get_no_redirect_client(&self, settings: &AppSettings) -> Result<Client> {
        let proxy_key = Self::normalize_proxy_key(&settings.proxy_url);
        if let Some((cached_key, client)) = self.no_redirect_client_cache.lock().unwrap().as_ref() {
            if cached_key == &proxy_key {
                return Ok(client.clone());
            }
        }
        let mut builder = Client::builder()
            .referer(false)
            .timeout(Duration::from_secs(30))
            .connect_timeout(Duration::from_secs(15))
            .redirect(reqwest::redirect::Policy::none())
            .user_agent("Mozilla/5.0 (Linux; Android 14) PrismX/1.0");
        if !proxy_key.is_empty() {
            let proxy = Proxy::all(&proxy_key)
                .map_err(|e| anyhow!("代理地址格式无效 ({proxy_key}): {e}"))?;
            builder = builder.proxy(proxy);
        }
        let client = builder.build()?;
        *self.no_redirect_client_cache.lock().unwrap() = Some((proxy_key, client.clone()));
        Ok(client)
    }

    fn normalize_proxy_key(raw: &str) -> String {
        let raw_proxy = raw.trim();
        if raw_proxy.is_empty() || raw_proxy.contains("://") {
            raw_proxy.to_string()
        } else {
            format!("http://{raw_proxy}")
        }
    }

    fn completed_file_exists(file_path: &str) -> bool {
        if file_path.is_empty() {
            return false;
        }
        // SAF / MediaStore content:// URIs cannot be probed via std::path::Path
        if file_path.starts_with("content://") {
            return true;
        }
        Path::new(file_path).exists()
    }

    pub fn enqueue_text(self: &Arc<Self>, raw_text: String) -> Result<String> {
        let trimmed = raw_text.trim().to_string();
        let (platform, extracted) = extract_supported_url(&trimmed)
            .ok_or_else(|| anyhow!("未识别到有效的 X / Instagram / 抖音链接"))?;
        let known_content_id = extract_content_id(platform, &extracted).unwrap_or_default();

        // Early deduplication if content_id is already completed and file still exists
        if !known_content_id.is_empty() {
            if let Ok(Some(done)) = self.db.has_completed_tweet(&known_content_id) {
                let exists = Self::completed_file_exists(&done.file_path);
                if exists {
                    let event = TaskEvent {
                        task_id: done.id.clone(),
                        status: TaskStatus::Skipped.as_str().to_string(),
                        progress: 1.0,
                        bytes_downloaded: done.bytes_downloaded,
                        bytes_total: done.bytes_total,
                        speed_bps: 0,
                        title: format!("@{} 已下载", done.author),
                        message: "该内容已在历史记录中，已跳过重复下载".to_string(),
                        file_path: done.file_path.clone(),
                        media_kind: done.media_kind.clone(),
                        should_scan_media: false,
                    };
                    self.emit(event);
                    return Ok(done.id);
                }
            }
        }

        let now = now_millis();
        let task_id = Uuid::new_v4().to_string();
        let task = DownloadTask {
            id: task_id.clone(),
            tweet_id: known_content_id,
            source_url: extracted.clone(),
            author: String::new(),
            text_preview: String::new(),
            media_kind: MediaKind::Video.as_str().to_string(),
            media_index: 1,
            media_url: String::new(),
            thumb_url: String::new(),
            local_thumb_path: String::new(),
            file_path: String::new(),
            file_name: String::new(),
            status: TaskStatus::Queued.as_str().to_string(),
            progress: 0.0,
            bytes_downloaded: 0,
            bytes_total: 0,
            speed_bps: 0,
            retries: 0,
            error_message: String::new(),
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_task(&task)?;
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Queued.as_str().to_string(),
            progress: 0.0,
            bytes_downloaded: 0,
            bytes_total: 0,
            speed_bps: 0,
            title: "已加入下载队列".to_string(),
            message: extracted,
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });

        let core = self.clone();
        let tid = task_id.clone();
        self.runtime.spawn(async move {
            core.process_parse_and_download(tid, false).await;
        });
        Ok(task_id)
    }

    pub fn retry_task(self: &Arc<Self>, task_id: String) -> Result<()> {
        let mut task = self
            .db
            .get_task(&task_id)?
            .ok_or_else(|| anyhow!("找不到任务: {task_id}"))?;
        if matches!(
            TaskStatus::from_db(&task.status),
            TaskStatus::Queued | TaskStatus::Parsing | TaskStatus::Downloading
        ) {
            return Ok(());
        }
        let task_staging = self.data_dir.join("staging").join(&task_id);
        if task_staging.is_dir() {
            std::fs::remove_dir_all(task_staging).ok();
        }
        task.status = TaskStatus::Queued.as_str().to_string();
        task.error_message.clear();
        task.retries = 0;
        task.progress = 0.0;
        task.bytes_downloaded = 0;
        task.speed_bps = 0;
        task.updated_at = now_millis();
        self.db.upsert_task(&task)?;
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Queued.as_str().to_string(),
            progress: 0.0,
            bytes_downloaded: 0,
            bytes_total: task.bytes_total,
            speed_bps: 0,
            title: if task.author.is_empty() {
                "正在重新排队".to_string()
            } else {
                format!("@{} 重新排队", task.author)
            },
            message: "等待重试下载".to_string(),
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });

        let core = self.clone();
        let has_direct_url = !task.media_url.is_empty();
        self.runtime.spawn(async move {
            if has_direct_url {
                core.run_single_download(task_id).await;
            } else {
                core.process_parse_and_download(task_id, true).await;
            }
        });
        Ok(())
    }

    pub fn pause_task(&self, task_id: &str) -> Result<()> {
        if let Some(tx) = self.cancel_tokens.lock().unwrap().remove(task_id) {
            let _ = tx.send(StopSignal::Pause);
        }
        if let Ok(Some(mut task)) = self.db.get_task(task_id) {
            if matches!(
                TaskStatus::from_db(&task.status),
                TaskStatus::Queued | TaskStatus::Parsing | TaskStatus::Downloading
            ) {
                task.status = TaskStatus::Paused.as_str().to_string();
                task.speed_bps = 0;
                task.updated_at = now_millis();
                self.db.upsert_task(&task).ok();
                self.emit(TaskEvent {
                    task_id: task.id.clone(),
                    status: TaskStatus::Paused.as_str().to_string(),
                    progress: task.progress,
                    bytes_downloaded: task.bytes_downloaded,
                    bytes_total: task.bytes_total,
                    speed_bps: 0,
                    title: if task.author.is_empty() {
                        "已暂停下载".to_string()
                    } else {
                        format!("@{} 已暂停", task.author)
                    },
                    message: if task.file_name.is_empty() {
                        task.source_url.clone()
                    } else {
                        task.file_name.clone()
                    },
                    file_path: String::new(),
                    media_kind: task.media_kind.clone(),
                    should_scan_media: false,
                });
            }
        }
        Ok(())
    }

    pub fn resume_task(self: &Arc<Self>, task_id: String) -> Result<()> {
        let mut task = self
            .db
            .get_task(&task_id)?
            .ok_or_else(|| anyhow!("找不到任务: {task_id}"))?;
        let status = TaskStatus::from_db(&task.status);
        if matches!(
            status,
            TaskStatus::Queued | TaskStatus::Parsing | TaskStatus::Downloading
        ) {
            return Ok(());
        }
        if status != TaskStatus::Paused {
            return self.retry_task(task_id);
        }
        task.status = TaskStatus::Queued.as_str().to_string();
        task.error_message.clear();
        task.speed_bps = 0;
        task.updated_at = now_millis();
        self.db.upsert_task(&task)?;
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Queued.as_str().to_string(),
            progress: task.progress,
            bytes_downloaded: task.bytes_downloaded,
            bytes_total: task.bytes_total,
            speed_bps: 0,
            title: if task.author.is_empty() {
                "正在继续下载".to_string()
            } else {
                format!("@{} 继续下载", task.author)
            },
            message: if task.file_name.is_empty() {
                "正在恢复下载".to_string()
            } else {
                task.file_name.clone()
            },
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });

        let core = self.clone();
        let has_direct_url = !task.media_url.is_empty();
        self.runtime.spawn(async move {
            if has_direct_url {
                core.run_single_download(task_id).await;
            } else {
                core.process_parse_and_download(task_id, true).await;
            }
        });
        Ok(())
    }

    pub fn cancel_task(&self, task_id: &str) -> Result<()> {
        if let Some(tx) = self.cancel_tokens.lock().unwrap().remove(task_id) {
            let _ = tx.send(StopSignal::Cancel);
        }
        let task_staging = self.data_dir.join("staging").join(task_id);
        if task_staging.is_dir() {
            std::fs::remove_dir_all(task_staging).ok();
        }
        if let Ok(Some(mut task)) = self.db.get_task(task_id) {
            if matches!(
                TaskStatus::from_db(&task.status),
                TaskStatus::Queued
                    | TaskStatus::Parsing
                    | TaskStatus::Downloading
                    | TaskStatus::Paused
            ) {
                task.status = TaskStatus::Cancelled.as_str().to_string();
                task.speed_bps = 0;
                task.updated_at = now_millis();
                self.db.upsert_task(&task).ok();
                self.emit(TaskEvent {
                    task_id: task.id.clone(),
                    status: TaskStatus::Cancelled.as_str().to_string(),
                    progress: task.progress,
                    bytes_downloaded: task.bytes_downloaded,
                    bytes_total: task.bytes_total,
                    speed_bps: 0,
                    title: "已取消下载".to_string(),
                    message: task.file_name.clone(),
                    file_path: String::new(),
                    media_kind: task.media_kind.clone(),
                    should_scan_media: false,
                });
            }
        }
        Ok(())
    }

    pub fn delete_task(&self, task_id: &str, delete_file: bool) -> Result<()> {
        self.cancel_task(task_id).ok();
        if let Some(removed) = self.db.delete_task(task_id)? {
            if delete_file && !removed.file_path.is_empty() && !removed.file_path.starts_with("content://") {
                std::fs::remove_file(&removed.file_path).ok();
            }
            if !removed.local_thumb_path.is_empty() {
                std::fs::remove_file(&removed.local_thumb_path).ok();
            }
        }
        let task_staging = self.data_dir.join("staging").join(task_id);
        if task_staging.is_dir() {
            std::fs::remove_dir_all(task_staging).ok();
        }
        Ok(())
    }

    pub fn update_task_file_path(&self, task_id: &str, file_path: String) {
        if let Ok(Some(mut task)) = self.db.get_task(task_id) {
            task.file_path = file_path.clone();
            task.updated_at = now_millis();
            self.db.upsert_task(&task).ok();
            self.emit(TaskEvent {
                task_id: task.id,
                status: "updated".to_string(),
                progress: task.progress,
                bytes_downloaded: task.bytes_downloaded,
                bytes_total: task.bytes_total,
                speed_bps: 0,
                title: String::new(),
                message: String::new(),
                file_path,
                media_kind: task.media_kind,
                should_scan_media: false,
            });
        }
    }

    fn release_slot(&self) {
        {
            let mut count = self.running_count.lock().unwrap();
            if *count > 0 {
                *count -= 1;
            }
        }
        self.slot_notify.notify_waiters();
    }

    async fn process_parse_and_download(self: Arc<Self>, task_id: String, force_redownload: bool) {
        let settings = self.db.load_settings().unwrap_or_default();
        let mut task = match self.db.get_task(&task_id) {
            Ok(Some(t)) => t,
            _ => return,
        };

        let (cancel_tx, mut cancel_rx) = watch::channel(StopSignal::None);
        self.cancel_tokens
            .lock()
            .unwrap()
            .insert(task_id.clone(), cancel_tx);

        let detected_platform = Platform::detect_from_url(&task.source_url);
        task.status = TaskStatus::Parsing.as_str().to_string();
        task.updated_at = now_millis();
        self.db.upsert_task(&task).ok();
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Parsing.as_str().to_string(),
            progress: 0.0,
            bytes_downloaded: 0,
            bytes_total: 0,
            speed_bps: 0,
            title: format!("正在解析 {} 链接", detected_platform.label()),
            message: task.source_url.clone(),
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });

        let client = match self.get_client(&settings) {
            Ok(c) => c,
            Err(e) => {
                self.mark_failed(&mut task, e.to_string());
                self.cancel_tokens.lock().unwrap().remove(&task_id);
                return;
            }
        };
        let direct_client = match self.get_direct_client() {
            Ok(c) => c,
            Err(e) => {
                self.mark_failed(&mut task, e.to_string());
                self.cancel_tokens.lock().unwrap().remove(&task_id);
                return;
            }
        };
        let no_redirect_client = match self.get_no_redirect_client(&settings) {
            Ok(c) => c,
            Err(e) => {
                self.mark_failed(&mut task, e.to_string());
                self.cancel_tokens.lock().unwrap().remove(&task_id);
                return;
            }
        };

        let parse_res = tokio::select! {
            res = resolve_and_parse(
                &client,
                &direct_client,
                &no_redirect_client,
                &task.source_url,
                &settings,
            ) => res,
            _ = cancel_rx.changed() => {
                self.cancel_tokens.lock().unwrap().remove(&task_id);
                return;
            }
        };

        let (platform, canonical_url, parsed) = match parse_res {
            Ok(res) => res,
            Err(e) => {
                if *cancel_rx.borrow() != StopSignal::None {
                    self.cancel_tokens.lock().unwrap().remove(&task_id);
                    return;
                }
                self.mark_failed(&mut task, e.to_string());
                self.cancel_tokens.lock().unwrap().remove(&task_id);
                return;
            }
        };

        if *cancel_rx.borrow() != StopSignal::None {
            self.cancel_tokens.lock().unwrap().remove(&task_id);
            return;
        }

        // Post-resolve deduplication (covers t.co / v.douyin.com / instagram.com/share short URLs)
        if !force_redownload {
            if let Ok(Some(done)) = self.db.has_completed_tweet(&parsed.tweet_id) {
                if Self::completed_file_exists(&done.file_path) {
                    self.db.delete_task(&task_id).ok();
                    self.cancel_tokens.lock().unwrap().remove(&task_id);
                    self.emit(TaskEvent {
                        task_id: task_id.clone(),
                        status: TaskStatus::Skipped.as_str().to_string(),
                        progress: 1.0,
                        bytes_downloaded: done.bytes_downloaded,
                        bytes_total: done.bytes_total,
                        speed_bps: 0,
                        title: format!("@{} 已下载", parsed.author),
                        message: "该内容已存在，已跳过重复下载".to_string(),
                        file_path: done.file_path,
                        media_kind: done.media_kind,
                        should_scan_media: false,
                    });
                    return;
                }
            }
        }

        let total = parsed.media.len();
        let safe_author = sanitize_filename(&parsed.author);

        // First media reuses the original task row; extras spawn sibling tasks
        let mut download_ids = Vec::with_capacity(total);
        let now = now_millis();

        for (idx, media) in parsed.media.into_iter().enumerate() {
            let item_index = (idx + 1) as i32;
            let file_name = build_media_filename(
                platform,
                &safe_author,
                &parsed.tweet_id,
                item_index,
                &media.ext,
            );
            let target_dir = match media.kind {
                MediaKind::Image => &self.pictures_dir,
                MediaKind::Video | MediaKind::Gif => &self.movies_dir,
            };
            let file_path = target_dir.join(&file_name).to_string_lossy().to_string();

            if idx == 0 {
                task.tweet_id = parsed.tweet_id.clone();
                task.source_url = canonical_url.clone();
                task.author = parsed.author.clone();
                task.text_preview = parsed.text_preview.clone();
                task.media_kind = media.kind.as_str().to_string();
                task.media_index = item_index;
                task.media_url = media.url;
                task.thumb_url = media.thumb_url;
                task.file_name = file_name;
                task.file_path = file_path;
                task.status = TaskStatus::Queued.as_str().to_string();
                task.updated_at = now;
                self.db.upsert_task(&task).ok();
                download_ids.push(task.id.clone());
            } else {
                let extra_id = Uuid::new_v4().to_string();
                let extra_task = DownloadTask {
                    id: extra_id.clone(),
                    tweet_id: parsed.tweet_id.clone(),
                    source_url: canonical_url.clone(),
                    author: parsed.author.clone(),
                    text_preview: parsed.text_preview.clone(),
                    media_kind: media.kind.as_str().to_string(),
                    media_index: item_index,
                    media_url: media.url,
                    thumb_url: media.thumb_url,
                    local_thumb_path: String::new(),
                    file_path,
                    file_name: file_name.clone(),
                    status: TaskStatus::Queued.as_str().to_string(),
                    progress: 0.0,
                    bytes_downloaded: 0,
                    bytes_total: 0,
                    speed_bps: 0,
                    retries: 0,
                    error_message: String::new(),
                    created_at: now + idx as i64,
                    updated_at: now + idx as i64,
                };
                self.db.upsert_task(&extra_task).ok();
                self.emit(TaskEvent {
                    task_id: extra_id.clone(),
                    status: TaskStatus::Queued.as_str().to_string(),
                    progress: 0.0,
                    bytes_downloaded: 0,
                    bytes_total: 0,
                    speed_bps: 0,
                    title: format!("@{} 已加入队列", parsed.author),
                    message: file_name,
                    file_path: String::new(),
                    media_kind: extra_task.media_kind,
                    should_scan_media: false,
                });
                download_ids.push(extra_id);
            }
        }

        self.cancel_tokens.lock().unwrap().remove(&task_id);

        for id in download_ids {
            let core_clone = self.clone();
            self.runtime.spawn(async move {
                core_clone.run_single_download(id).await;
            });
        }
    }

    async fn run_single_download(self: Arc<Self>, task_id: String) {
        let settings = self.db.load_settings().unwrap_or_default();
        let (cancel_tx, mut cancel_rx) = watch::channel(StopSignal::None);
        self.cancel_tokens
            .lock()
            .unwrap()
            .insert(task_id.clone(), cancel_tx);

        let acquired = self
            .acquire_slot_or_cancel(settings.max_concurrent as usize, &mut cancel_rx)
            .await;

        let res = if acquired {
            self.execute_download_with_retries(&task_id, &settings, &mut cancel_rx)
                .await
        } else {
            Ok(())
        };

        if acquired {
            self.release_slot();
        }
        self.cancel_tokens.lock().unwrap().remove(&task_id);

        if let Err(e) = res {
            if let Ok(Some(mut task)) = self.db.get_task(&task_id) {
                if task.status != TaskStatus::Cancelled.as_str()
                    && task.status != TaskStatus::Paused.as_str()
                {
                    self.mark_failed(&mut task, e.to_string());
                }
            }
        }
    }

    async fn acquire_slot_or_cancel(
        &self,
        max_concurrent: usize,
        cancel_rx: &mut watch::Receiver<StopSignal>,
    ) -> bool {
        let cap = max_concurrent.clamp(1, 8);
        loop {
            if *cancel_rx.borrow() != StopSignal::None {
                return false;
            }
            {
                let mut count = self.running_count.lock().unwrap();
                if *count < cap {
                    *count += 1;
                    return true;
                }
            }
            tokio::select! {
                _ = self.slot_notify.notified() => {}
                _ = cancel_rx.changed() => {
                    if *cancel_rx.borrow() != StopSignal::None {
                        return false;
                    }
                }
            }
        }
    }

    async fn execute_download_with_retries(
        &self,
        task_id: &str,
        settings: &AppSettings,
        cancel_rx: &mut watch::Receiver<StopSignal>,
    ) -> Result<()> {
        let mut task = self
            .db
            .get_task(task_id)?
            .ok_or_else(|| anyhow!("任务不存在"))?;

        if task.status == TaskStatus::Cancelled.as_str()
            || task.status == TaskStatus::Paused.as_str()
            || *cancel_rx.borrow() != StopSignal::None
        {
            return Ok(());
        }

        let platform = detect_task_platform(&task);
        let primary_client = if platform == Platform::Douyin {
            self.get_direct_client()?
        } else {
            self.get_client(settings)?
        };
        let fallback_proxy_client =
            if platform == Platform::Douyin && !settings.proxy_url.trim().is_empty() {
                self.get_client(settings).ok()
            } else {
                None
            };
        let max_attempts = (settings.max_retries.max(0) + 1) as usize;

        for attempt in 1..=max_attempts {
            if *cancel_rx.borrow() != StopSignal::None {
                return Ok(());
            }

            let active_client = if attempt > 1 {
                fallback_proxy_client.as_ref().unwrap_or(&primary_client)
            } else {
                &primary_client
            };

            task.status = TaskStatus::Downloading.as_str().to_string();
            task.retries = (attempt - 1) as i32;
            task.error_message.clear();
            task.updated_at = now_millis();
            self.db.upsert_task(&task).ok();

            match self
                .stream_to_file(active_client, platform, attempt, &mut task, cancel_rx)
                .await
            {
                Ok(StreamOutcome::Completed) => {
                    // Best-effort local thumbnail download
                    if !task.thumb_url.is_empty() && task.local_thumb_path.is_empty() {
                        if let Ok(tp) = self
                            .download_thumbnail(active_client, platform, &task.id, &task.thumb_url)
                            .await
                        {
                            task.local_thumb_path = tp;
                        }
                    }
                    task.status = TaskStatus::Completed.as_str().to_string();
                    task.progress = 1.0;
                    task.speed_bps = 0;
                    task.updated_at = now_millis();
                    self.db.upsert_task(&task).ok();
                    self.emit(TaskEvent {
                        task_id: task.id.clone(),
                        status: TaskStatus::Completed.as_str().to_string(),
                        progress: 1.0,
                        bytes_downloaded: task.bytes_downloaded,
                        bytes_total: task.bytes_total.max(task.bytes_downloaded),
                        speed_bps: 0,
                        title: format!("@{} 下载完成", task.author),
                        message: task.file_name.clone(),
                        file_path: task.file_path.clone(),
                        media_kind: task.media_kind.clone(),
                        should_scan_media: true,
                    });
                    return Ok(());
                }
                Ok(StreamOutcome::Paused | StreamOutcome::Cancelled) => {
                    return Ok(());
                }
                Err(e) => {
                    if *cancel_rx.borrow() != StopSignal::None {
                        return Ok(());
                    }
                    if attempt < max_attempts {
                        let delay_ms = match attempt {
                            1 => 1500,
                            2 => 3500,
                            _ => 6000,
                        };
                        self.emit(TaskEvent {
                            task_id: task.id.clone(),
                            status: TaskStatus::Downloading.as_str().to_string(),
                            progress: task.progress,
                            bytes_downloaded: task.bytes_downloaded,
                            bytes_total: task.bytes_total,
                            speed_bps: 0,
                            title: format!(
                                "@{} 重试中 ({attempt}/{})",
                                task.author, settings.max_retries
                            ),
                            message: e.to_string(),
                            file_path: String::new(),
                            media_kind: task.media_kind.clone(),
                            should_scan_media: false,
                        });
                        tokio::select! {
                            _ = tokio::time::sleep(Duration::from_millis(delay_ms)) => {}
                            _ = cancel_rx.changed() => {
                                if *cancel_rx.borrow() != StopSignal::None {
                                    return Ok(());
                                }
                            }
                        }
                    } else {
                        return Err(e);
                    }
                }
            }
        }
        Ok(())
    }

    async fn stream_to_file(
        &self,
        client: &Client,
        platform: Platform,
        attempt: usize,
        task: &mut DownloadTask,
        cancel_rx: &mut watch::Receiver<StopSignal>,
    ) -> Result<StreamOutcome> {
        // Always stage in an isolated per-task directory inside app-private data_dir
        let staging_dir = self.data_dir.join("staging").join(&task.id);
        tokio::fs::create_dir_all(&staging_dir).await?;
        let file_name = if task.file_name.is_empty() {
            format!("{}.mp4", task.id)
        } else {
            task.file_name.clone()
        };
        let part_path = staging_dir.join(format!("{}.part", task.id));
        let staged_file = staging_dir.join(&file_name);

        let existing_len = tokio::fs::metadata(&part_path)
            .await
            .map(|m| m.len())
            .unwrap_or(0);

        let request_url = if platform == Platform::Douyin
            && attempt.is_multiple_of(2)
            && task.media_url.contains("aweme.snssdk.com")
            && task.media_url.contains("line=0")
        {
            task.media_url.replacen("line=0", "line=1", 1)
        } else {
            task.media_url.clone()
        };

        #[cfg(target_os = "android")]
        log::info!(
            "PrismX downloading media url={} resume_from={}",
            request_url,
            existing_len
        );

        let (ua_opt, referer_opt) = media_request_headers(platform);
        let mut req = client.get(&request_url);
        if let Some(referer) = referer_opt {
            req = req.header("Referer", referer);
        }
        if let Some(ua) = ua_opt {
            req = req.header("User-Agent", ua);
        }
        if existing_len > 0 {
            req = req.header("Range", format!("bytes={existing_len}-"));
        }

        let resp = tokio::select! {
            res = req.send() => res?,
            _ = cancel_rx.changed() => {
                let sig = *cancel_rx.borrow();
                return match sig {
                    StopSignal::Pause => Ok(StreamOutcome::Paused),
                    _ => {
                        tokio::fs::remove_file(&part_path).await.ok();
                        Ok(StreamOutcome::Cancelled)
                    }
                };
            }
        };

        let status = resp.status();
        let (mut file, mut downloaded, total_size) = if existing_len > 0
            && status == reqwest::StatusCode::PARTIAL_CONTENT
        {
            let total = resp
                .content_length()
                .map(|rem| existing_len + rem)
                .unwrap_or(task.bytes_total);
            let f = tokio::fs::OpenOptions::new()
                .append(true)
                .open(&part_path)
                .await?;
            (f, existing_len, total)
        } else if existing_len > 0
            && status == reqwest::StatusCode::RANGE_NOT_SATISFIABLE
            && task.bytes_total > 0
            && existing_len >= task.bytes_total
        {
            // Already downloaded in full before pause
            tokio::fs::rename(&part_path, &staged_file).await?;
            task.file_path = staged_file.to_string_lossy().to_string();
            task.bytes_downloaded = existing_len;
            return Ok(StreamOutcome::Completed);
        } else {
            if !status.is_success() {
                return Err(anyhow!("下载请求失败: HTTP {status}"));
            }
            let total = resp.content_length().unwrap_or(0);
            let f = tokio::fs::File::create(&part_path).await?;
            (f, 0u64, total)
        };

        let sig = *cancel_rx.borrow();
        if sig != StopSignal::None {
            drop(file);
            return Ok(if sig == StopSignal::Pause {
                StreamOutcome::Paused
            } else {
                tokio::fs::remove_file(&part_path).await.ok();
                StreamOutcome::Cancelled
            });
        }

        let initial_progress = if total_size > 0 {
            (downloaded as f64 / total_size as f64).clamp(0.0, 0.99)
        } else {
            0.0
        };
        task.bytes_total = total_size;
        task.bytes_downloaded = downloaded;
        task.progress = initial_progress;
        task.updated_at = now_millis();
        self.db.upsert_task(task).ok();
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Downloading.as_str().to_string(),
            progress: initial_progress,
            bytes_downloaded: downloaded,
            bytes_total: total_size,
            speed_bps: 0,
            title: format!("@{} 下载中", task.author),
            message: task.file_name.clone(),
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });

        let mut stream = resp.bytes_stream();
        let mut last_emit = Instant::now();
        let mut last_bytes = downloaded;

        loop {
            let next_chunk = tokio::select! {
                c = stream.next() => c,
                _ = cancel_rx.changed() => {
                    let sig = *cancel_rx.borrow();
                    if sig == StopSignal::Pause {
                        file.flush().await.ok();
                        drop(file);
                        let progress = if total_size > 0 {
                            (downloaded as f64 / total_size as f64).clamp(0.0, 0.99)
                        } else {
                            task.progress
                        };
                        task.bytes_downloaded = downloaded;
                        task.bytes_total = total_size;
                        task.progress = progress;
                        task.speed_bps = 0;
                        task.status = TaskStatus::Paused.as_str().to_string();
                        task.updated_at = now_millis();
                        self.db.upsert_task(task).ok();
                        return Ok(StreamOutcome::Paused);
                    }
                    drop(file);
                    tokio::fs::remove_file(&part_path).await.ok();
                    return Ok(StreamOutcome::Cancelled);
                }
            };
            let Some(chunk) = next_chunk else {
                break;
            };
            let bytes = match chunk {
                Ok(b) => b,
                Err(e) => {
                    file.flush().await.ok();
                    drop(file);
                    return Err(e.into());
                }
            };
            if let Err(e) = file.write_all(&bytes).await {
                drop(file);
                tokio::fs::remove_file(&part_path).await.ok();
                return Err(e.into());
            }
            downloaded += bytes.len() as u64;

            let elapsed = last_emit.elapsed();
            if elapsed >= Duration::from_millis(250) {
                let sig = *cancel_rx.borrow();
                if sig != StopSignal::None {
                    if sig == StopSignal::Pause {
                        file.flush().await.ok();
                        drop(file);
                        let progress = if total_size > 0 {
                            (downloaded as f64 / total_size as f64).clamp(0.0, 0.99)
                        } else {
                            task.progress
                        };
                        task.bytes_downloaded = downloaded;
                        task.bytes_total = total_size;
                        task.progress = progress;
                        task.speed_bps = 0;
                        task.status = TaskStatus::Paused.as_str().to_string();
                        task.updated_at = now_millis();
                        self.db.upsert_task(task).ok();
                        return Ok(StreamOutcome::Paused);
                    }
                    drop(file);
                    tokio::fs::remove_file(&part_path).await.ok();
                    return Ok(StreamOutcome::Cancelled);
                }
                let speed = ((downloaded.saturating_sub(last_bytes)) as f64
                    / elapsed.as_secs_f64().max(0.05)) as u64;
                last_bytes = downloaded;
                last_emit = Instant::now();
                let progress = if total_size > 0 {
                    (downloaded as f64 / total_size as f64).clamp(0.0, 0.99)
                } else {
                    0.0
                };
                task.bytes_downloaded = downloaded;
                task.progress = progress;
                task.speed_bps = speed;
                task.updated_at = now_millis();
                self.db.upsert_task(task).ok();
                self.emit(TaskEvent {
                    task_id: task.id.clone(),
                    status: TaskStatus::Downloading.as_str().to_string(),
                    progress,
                    bytes_downloaded: downloaded,
                    bytes_total: total_size,
                    speed_bps: speed,
                    title: format!("@{} 下载中", task.author),
                    message: task.file_name.clone(),
                    file_path: String::new(),
                    media_kind: task.media_kind.clone(),
                    should_scan_media: false,
                });
            }
        }

        file.flush().await?;
        drop(file);

        if *cancel_rx.borrow() == StopSignal::Cancel {
            tokio::fs::remove_file(&part_path).await.ok();
            return Ok(StreamOutcome::Cancelled);
        }

        // On Android, always keep the finished file in staging/<task_id>/<file_name>
        // so MediaStoreHelper commits it cleanly to the user's chosen MediaStore/SAF target.
        #[cfg(target_os = "android")]
        let final_path = {
            tokio::fs::rename(&part_path, &staged_file).await?;
            staged_file
        };
        #[cfg(not(target_os = "android"))]
        let final_path = {
            let dest = PathBuf::from(&task.file_path);
            match dest.parent().map(std::fs::create_dir_all) {
                Some(Ok(())) | None => match tokio::fs::rename(&part_path, &dest).await {
                    Ok(()) => dest,
                    Err(_) => match tokio::fs::copy(&part_path, &dest).await {
                        Ok(_) => {
                            tokio::fs::remove_file(&part_path).await.ok();
                            dest
                        }
                        Err(_) => {
                            tokio::fs::rename(&part_path, &staged_file).await?;
                            staged_file
                        }
                    },
                },
                Some(Err(_)) => {
                    tokio::fs::rename(&part_path, &staged_file).await?;
                    staged_file
                }
            }
        };
        task.file_path = final_path.to_string_lossy().to_string();
        task.bytes_downloaded = downloaded;
        if task.bytes_total == 0 {
            task.bytes_total = downloaded;
        }
        Ok(StreamOutcome::Completed)
    }

    async fn download_thumbnail(
        &self,
        client: &Client,
        platform: Platform,
        task_id: &str,
        url: &str,
    ) -> Result<String> {
        let thumb_path = self.data_dir.join("thumbs").join(format!("{task_id}.jpg"));
        let (ua_opt, referer_opt) = media_request_headers(platform);
        let mut req = client.get(url);
        if let Some(referer) = referer_opt {
            req = req.header("Referer", referer);
        }
        if let Some(ua) = ua_opt {
            req = req.header("User-Agent", ua);
        }
        let resp = req.send().await?;
        if !resp.status().is_success() {
            return Err(anyhow!("thumb http {}", resp.status()));
        }
        let bytes = resp.bytes().await?;
        tokio::fs::write(&thumb_path, &bytes).await?;
        Ok(thumb_path.to_string_lossy().to_string())
    }

    fn mark_failed(&self, task: &mut DownloadTask, error: String) {
        #[cfg(target_os = "android")]
        log::error!("PrismX task {} failed: {}", task.id, error);
        task.status = TaskStatus::Failed.as_str().to_string();
        task.speed_bps = 0;
        task.error_message = error.clone();
        task.updated_at = now_millis();
        self.db.upsert_task(task).ok();
        self.emit(TaskEvent {
            task_id: task.id.clone(),
            status: TaskStatus::Failed.as_str().to_string(),
            progress: task.progress,
            bytes_downloaded: task.bytes_downloaded,
            bytes_total: task.bytes_total,
            speed_bps: 0,
            title: if task.author.is_empty() {
                "解析 / 下载失败".to_string()
            } else {
                format!("@{} 下载失败", task.author)
            },
            message: error,
            file_path: String::new(),
            media_kind: task.media_kind.clone(),
            should_scan_media: false,
        });
    }
}

fn detect_task_platform(task: &DownloadTask) -> Platform {
    if task.tweet_id.starts_with("dy:") {
        Platform::Douyin
    } else if task.tweet_id.starts_with("ig:") {
        Platform::Instagram
    } else if !task.source_url.is_empty() {
        Platform::detect_from_url(&task.source_url)
    } else {
        Platform::detect_from_url(&task.media_url)
    }
}

fn media_request_headers(platform: Platform) -> (Option<&'static str>, Option<&'static str>) {
    match platform {
        // Domestic Douyin CDN nodes (e.g. CMCC) reject unexpected Referer headers
        // such as aweme.snssdk.com; send mobile UA with no Referer.
        Platform::Douyin => (Some(douyin::MOBILE_SAFARI_UA), None),
        Platform::Instagram => (
            Some("Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)"),
            None,
        ),
        Platform::X => (None, Some("https://x.com/")),
    }
}

fn build_media_filename(
    platform: Platform,
    safe_author: &str,
    content_id: &str,
    item_index: i32,
    ext: &str,
) -> String {
    match platform {
        Platform::X => format!("@{safe_author}_{content_id}_{item_index}.{ext}"),
        Platform::Instagram => {
            let short_id = content_id.strip_prefix("ig:").unwrap_or(content_id);
            format!("ig_@{safe_author}_{short_id}_{item_index}.{ext}")
        }
        Platform::Douyin => {
            let short_id = content_id.strip_prefix("dy:").unwrap_or(content_id);
            format!("dy_@{safe_author}_{short_id}_{item_index}.{ext}")
        }
    }
}

fn sanitize_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| match c {
            '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\n' | '\r' => '_',
            _ => c,
        })
        .collect();
    if cleaned.is_empty() {
        "user".to_string()
    } else {
        cleaned.chars().take(32).collect()
    }
}
