use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub enum TaskStatus {
    Queued,
    Parsing,
    Downloading,
    Paused,
    Completed,
    Skipped,
    Failed,
    Cancelled,
}

impl TaskStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            TaskStatus::Queued => "queued",
            TaskStatus::Parsing => "parsing",
            TaskStatus::Downloading => "downloading",
            TaskStatus::Paused => "paused",
            TaskStatus::Completed => "completed",
            TaskStatus::Skipped => "skipped",
            TaskStatus::Failed => "failed",
            TaskStatus::Cancelled => "cancelled",
        }
    }

    pub fn from_db(s: &str) -> Self {
        match s {
            "queued" => TaskStatus::Queued,
            "parsing" => TaskStatus::Parsing,
            "downloading" => TaskStatus::Downloading,
            "paused" => TaskStatus::Paused,
            "completed" => TaskStatus::Completed,
            "skipped" => TaskStatus::Skipped,
            "failed" => TaskStatus::Failed,
            "cancelled" => TaskStatus::Cancelled,
            _ => TaskStatus::Queued,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub enum MediaKind {
    Video,
    Gif,
    Image,
}

impl MediaKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            MediaKind::Video => "video",
            MediaKind::Gif => "gif",
            MediaKind::Image => "image",
        }
    }

    pub fn from_db(s: &str) -> Self {
        match s {
            "gif" => MediaKind::Gif,
            "image" => MediaKind::Image,
            _ => MediaKind::Video,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DownloadTask {
    pub id: String,
    pub tweet_id: String,
    pub source_url: String,
    pub author: String,
    pub text_preview: String,
    pub media_kind: String,
    pub media_index: i32,
    pub media_url: String,
    pub thumb_url: String,
    pub local_thumb_path: String,
    pub file_path: String,
    pub file_name: String,
    pub status: String,
    pub progress: f64,
    pub bytes_downloaded: u64,
    pub bytes_total: u64,
    pub speed_bps: u64,
    pub retries: i32,
    pub error_message: String,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub preferred_quality: String, // "best" | "720p" | "480p"
    pub max_concurrent: i32,
    pub max_retries: i32,
    pub proxy_url: String,
    pub x_cookie: String,
    pub download_images: bool,
    pub download_gifs: bool,
    #[serde(default)]
    pub fx_api_base: String,
    #[serde(default)]
    pub vx_api_base: String,
    #[serde(default)]
    pub enable_graphql_fallback: bool,
    #[serde(default)]
    pub graphql_query_id: String,
    #[serde(default = "default_true")]
    pub enable_html_meta_fallback: bool,
    #[serde(default)]
    pub movies_dir: String,
    #[serde(default)]
    pub pictures_dir: String,
}

fn default_true() -> bool {
    true
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            preferred_quality: "best".to_string(),
            max_concurrent: 3,
            max_retries: 2,
            proxy_url: String::new(),
            x_cookie: String::new(),
            download_images: true,
            download_gifs: true,
            fx_api_base: String::new(),
            vx_api_base: String::new(),
            enable_graphql_fallback: false,
            graphql_query_id: String::new(),
            enable_html_meta_fallback: true,
            movies_dir: String::new(),
            pictures_dir: String::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParsedMedia {
    pub kind: MediaKind,
    pub url: String,
    pub thumb_url: String,
    pub width: u32,
    pub height: u32,
    pub bitrate: u64,
    pub ext: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParsedTweet {
    pub tweet_id: String,
    pub author: String,
    pub text_preview: String,
    pub media: Vec<ParsedMedia>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TaskEvent {
    pub task_id: String,
    pub status: String,
    pub progress: f64,
    pub bytes_downloaded: u64,
    pub bytes_total: u64,
    pub speed_bps: u64,
    pub title: String,
    pub message: String,
    pub file_path: String,
    pub media_kind: String,
    pub should_scan_media: bool,
}
