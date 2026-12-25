use crate::core::downloader::AppCore;
use crate::core::models::TaskEvent;
use jni::objects::{GlobalRef, JClass, JObject, JString, JValue};
use jni::sys::jboolean;
use jni::{JNIEnv, JavaVM};
use std::sync::{Mutex, OnceLock};

static JVM: OnceLock<JavaVM> = OnceLock::new();
static CALLBACK_OBJ: OnceLock<Mutex<Option<GlobalRef>>> = OnceLock::new();

fn ensure_callback_slot() -> &'static Mutex<Option<GlobalRef>> {
    CALLBACK_OBJ.get_or_init(|| Mutex::new(None))
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeInit(
    mut env: JNIEnv,
    _class: JClass,
    data_dir: JString,
    movies_dir: JString,
    pictures_dir: JString,
) -> jboolean {
    let _ = android_logger::init_once(
        android_logger::Config::default().with_max_level(log::LevelFilter::Info),
    );
    if let Ok(vm) = env.get_java_vm() {
        let _ = JVM.set(vm);
    }

    let data: String = match env.get_string(&data_dir) {
        Ok(s) => s.into(),
        Err(_) => return 0,
    };
    let movies: String = match env.get_string(&movies_dir) {
        Ok(s) => s.into(),
        Err(_) => return 0,
    };
    let pictures: String = match env.get_string(&pictures_dir) {
        Ok(s) => s.into(),
        Err(_) => return 0,
    };

    match AppCore::init(data, movies, pictures) {
        Ok(core) => {
            core.set_native_listener(Box::new(|ev: TaskEvent| {
                dispatch_event_to_kotlin(&ev);
            }));
            1
        }
        Err(e) => {
            log::error!("PrismX nativeInit failed: {e}");
            0
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeRegisterCallback(
    env: JNIEnv,
    _class: JClass,
    callback: JObject,
) {
    if let Ok(vm) = env.get_java_vm() {
        let _ = JVM.set(vm);
    }
    if let Ok(gref) = env.new_global_ref(callback) {
        let mut slot = ensure_callback_slot().lock().unwrap();
        *slot = Some(gref);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeClearCallback(
    env: JNIEnv,
    _class: JClass,
    callback: JObject,
) {
    let Some(slot) = CALLBACK_OBJ.get() else {
        return;
    };
    let mut guard = slot.lock().unwrap();
    if let Some(existing) = guard.as_ref() {
        if env.is_same_object(existing.as_obj(), callback).unwrap_or(false) {
            *guard = None;
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeEnqueueText<'local>(
    mut env: JNIEnv<'local>,
    _class: JClass<'local>,
    raw_text: JString<'local>,
) -> JString<'local> {
    let text: String = match env.get_string(&raw_text) {
        Ok(s) => s.into(),
        Err(_) => return env.new_string("ERR:invalid string").unwrap(),
    };
    let Some(core) = AppCore::global() else {
        return env.new_string("ERR:core not initialized").unwrap();
    };
    match core.enqueue_text(text) {
        Ok(task_id) => env.new_string(format!("OK:{task_id}")).unwrap(),
        Err(e) => env.new_string(format!("ERR:{e}")).unwrap(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeRetryTask(
    mut env: JNIEnv,
    _class: JClass,
    task_id: JString,
) {
    let Ok(id): Result<String, _> = env.get_string(&task_id).map(|s| s.into()) else {
        return;
    };
    if let Some(core) = AppCore::global() {
        let _ = core.retry_task(id);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativePauseTask(
    mut env: JNIEnv,
    _class: JClass,
    task_id: JString,
) {
    let Ok(id): Result<String, _> = env.get_string(&task_id).map(|s| s.into()) else {
        return;
    };
    if let Some(core) = AppCore::global() {
        let _ = core.pause_task(&id);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeResumeTask(
    mut env: JNIEnv,
    _class: JClass,
    task_id: JString,
) {
    let Ok(id): Result<String, _> = env.get_string(&task_id).map(|s| s.into()) else {
        return;
    };
    if let Some(core) = AppCore::global() {
        let _ = core.resume_task(id);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeCancelTask(
    mut env: JNIEnv,
    _class: JClass,
    task_id: JString,
) {
    let Ok(id): Result<String, _> = env.get_string(&task_id).map(|s| s.into()) else {
        return;
    };
    if let Some(core) = AppCore::global() {
        let _ = core.cancel_task(&id);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeSyncActiveTasks(
    _env: JNIEnv,
    _class: JClass,
) {
    if let Some(core) = AppCore::global() {
        core.sync_active_tasks_to_native();
    }
}

#[no_mangle]
pub extern "system" fn Java_com_prismx_app_NativeBridge_nativeUpdateTaskFilePath(
    mut env: JNIEnv,
    _class: JClass,
    task_id: JString,
    file_path: JString,
) {
    let Ok(id): Result<String, _> = env.get_string(&task_id).map(|s| s.into()) else {
        return;
    };
    let Ok(path): Result<String, _> = env.get_string(&file_path).map(|s| s.into()) else {
        return;
    };
    if let Some(core) = AppCore::global() {
        core.update_task_file_path(&id, path);
    }
}

fn dispatch_event_to_kotlin(ev: &TaskEvent) {
    let Some(vm) = JVM.get() else {
        return;
    };
    let Some(slot) = CALLBACK_OBJ.get() else {
        return;
    };
    let callback_guard = slot.lock().unwrap();
    let Some(cb) = callback_guard.as_ref() else {
        return;
    };

    let Ok(mut env) = vm.attach_current_thread() else {
        return;
    };

    let Ok(j_task_id) = env.new_string(&ev.task_id) else {
        return;
    };
    let Ok(j_status) = env.new_string(&ev.status) else {
        return;
    };
    let Ok(j_title) = env.new_string(&ev.title) else {
        return;
    };
    let Ok(j_msg) = env.new_string(&ev.message) else {
        return;
    };
    let Ok(j_path) = env.new_string(&ev.file_path) else {
        return;
    };
    let Ok(j_kind) = env.new_string(&ev.media_kind) else {
        return;
    };

    if let Err(e) = env.call_method(
        cb.as_obj(),
        "onTaskEvent",
        "(Ljava/lang/String;Ljava/lang/String;DJJLjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Z)V",
        &[
            JValue::Object(&j_task_id),
            JValue::Object(&j_status),
            JValue::Double(ev.progress),
            JValue::Long(ev.bytes_downloaded as i64),
            JValue::Long(ev.bytes_total as i64),
            JValue::Object(&j_title),
            JValue::Object(&j_msg),
            JValue::Object(&j_path),
            JValue::Object(&j_kind),
            JValue::Bool(if ev.should_scan_media { 1 } else { 0 }),
        ],
    ) {
        log::error!("PrismX JNI onTaskEvent failed: {e:?}");
        let _ = env.exception_describe();
    }
    let _ = env.exception_clear();
}
