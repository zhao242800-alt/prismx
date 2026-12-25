use crate::core::downloader::AppCore;
use crate::core::models::{AppSettings, DownloadTask, TaskEvent};
use crate::core::parser::extract_x_url as core_extract_x_url;
use crate::frb_generated::StreamSink;
use flutter_rust_bridge::frb;

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

pub fn init_core(data_dir: String, movies_dir: String, pictures_dir: String) -> Result<(), String> {
    AppCore::init(data_dir, movies_dir, pictures_dir)
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn extract_x_url(text: String) -> Option<String> {
    core_extract_x_url(&text)
}

pub fn submit_url(raw_text: String) -> Result<String, String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.enqueue_text(raw_text).map_err(|e| e.to_string())
}

pub fn list_active_tasks() -> Result<Vec<DownloadTask>, String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.db.list_active_tasks().map_err(|e| e.to_string())
}

pub fn list_history_tasks() -> Result<Vec<DownloadTask>, String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.db.list_history_tasks().map_err(|e| e.to_string())
}

pub fn retry_task(task_id: String) -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.retry_task(task_id).map_err(|e| e.to_string())
}

pub fn cancel_task(task_id: String) -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.cancel_task(&task_id).map_err(|e| e.to_string())
}

pub fn delete_task(task_id: String, delete_file: bool) -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.delete_task(&task_id, delete_file)
        .map_err(|e| e.to_string())
}

pub fn clear_non_running_tasks() -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.db
        .clear_non_running_tasks()
        .map_err(|e| e.to_string())
}

pub fn get_settings() -> Result<AppSettings, String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.db.load_settings().map_err(|e| e.to_string())
}

pub fn save_settings(settings: AppSettings) -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    core.db.save_settings(&settings).map_err(|e| e.to_string())
}

pub fn subscribe_events(sink: StreamSink<TaskEvent>) -> Result<(), String> {
    let core = AppCore::global().ok_or_else(|| "核心尚未初始化".to_string())?;
    let mut rx = core.subscribe();
    std::thread::spawn(move || loop {
        match rx.blocking_recv() {
            Ok(ev) => {
                if sink.add(ev).is_err() {
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
    Ok(())
}
