#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod net_engine;
mod store;

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use net_engine::{is_safe_name, NetEngine, SharedEngine, ShellCmd};
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use store::MacViseStore;
use tauri::{AppHandle, State};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;
use tokio::sync::Mutex;

struct AppState {
    store: MacViseStore,
    engine: SharedEngine,
}

#[tauri::command]
fn app_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

#[tauri::command]
fn settings_get(state: State<AppState>) -> Value {
    state.store.get_settings()
}

#[tauri::command]
fn settings_save(state: State<AppState>, partial: Value) -> Value {
    state.store.save_settings(partial)
}

#[tauri::command]
fn profiles_list(state: State<AppState>) -> Vec<Value> {
    state.store.get_profiles()
}

#[tauri::command]
fn profiles_save(state: State<AppState>, profile: Value) -> Vec<Value> {
    state.store.save_profile(profile)
}

#[tauri::command]
fn profiles_delete(state: State<AppState>, id: String) -> Vec<Value> {
    state.store.delete_profile(&id)
}

#[tauri::command]
fn profiles_update_bookmarks(state: State<AppState>, id: String, bookmarks: Value) -> Vec<Value> {
    state.store.update_bookmarks(&id, bookmarks)
}

#[tauri::command]
fn profiles_import_ssh_config(state: State<AppState>) -> Value {
    state.store.import_ssh_config()
}

#[tauri::command]
fn keys_generate(state: State<AppState>, name: String, algorithm: String) -> Result<Value, String> {
    state.store.generate_ssh_key(&name, &algorithm)
}

#[tauri::command]
async fn vault_export(app: AppHandle, state: State<'_, AppState>, passphrase: String) -> Result<Value, String> {
    let data = state.store.export_vault(&passphrase)?;
    let path = app
        .dialog()
        .file()
        .set_file_name("macvise_vault.macvise")
        .add_filter("Coffre MacVise", &["macvise"])
        .blocking_save_file();
    match path {
        Some(fp) => {
            let p = fp.into_path().map_err(|e| e.to_string())?;
            fs::write(&p, data).map_err(|e| e.to_string())?;
            Ok(json!({ "canceled": false, "path": p.display().to_string() }))
        }
        None => Ok(json!({ "canceled": true })),
    }
}

#[tauri::command]
async fn vault_import(app: AppHandle, state: State<'_, AppState>, passphrase: String) -> Result<Value, String> {
    let path = app
        .dialog()
        .file()
        .add_filter("Coffre MacVise", &["macvise"])
        .blocking_pick_file();
    match path {
        Some(fp) => {
            let p = fp.into_path().map_err(|e| e.to_string())?;
            let raw = fs::read_to_string(&p).map_err(|e| e.to_string())?;
            let mut out = state.store.import_vault(&raw, &passphrase)?;
            if let Value::Object(ref mut m) = out {
                m.insert("canceled".into(), json!(false));
            }
            Ok(out)
        }
        None => Ok(json!({ "canceled": true })),
    }
}

#[tauri::command]
async fn dialog_pick_key(app: AppHandle) -> String {
    let ssh_dir = dirs::home_dir().unwrap_or_default().join(".ssh");
    let path = app
        .dialog()
        .file()
        .set_directory(ssh_dir)
        .blocking_pick_file();
    path.and_then(|f| f.into_path().ok())
        .map(|p| p.display().to_string())
        .unwrap_or_default()
}

#[tauri::command]
fn app_open_external(app: AppHandle, url: String) {
    if url.starts_with("https://") {
        let _ = app.opener().open_url(url, None::<&str>);
    }
}

#[tauri::command]
async fn app_check_update() -> Value {
    json!({ "available": false, "current": env!("CARGO_PKG_VERSION") })
}

// MARK: - Local FS
#[tauri::command]
fn local_home() -> String {
    dirs::home_dir()
        .unwrap_or_else(|| PathBuf::from("/"))
        .display()
        .to_string()
}

#[tauri::command]
fn local_list(dir_path: Option<String>) -> Result<Value, String> {
    let target = match dir_path {
        Some(p) if !p.trim().is_empty() => PathBuf::from(p),
        _ => dirs::home_dir().unwrap_or_else(|| PathBuf::from("/")),
    };
    let abs = fs::canonicalize(&target).unwrap_or(target.clone());
    let parent = abs
        .parent()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|| abs.display().to_string());
    let entries = fs::read_dir(&abs).map_err(|e| e.to_string())?;
    let mut items = Vec::new();
    for ent in entries.flatten() {
        let p = ent.path();
        let name = ent.file_name().to_string_lossy().to_string();
        let meta = ent.metadata().ok();
        let is_dir = meta.as_ref().map(|m| m.is_dir()).unwrap_or(false);
        let size = meta.as_ref().map(|m| m.len()).unwrap_or(0);
        let mtime = meta
            .as_ref()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        items.push(json!({
            "name": name,
            "path": p.display().to_string(),
            "isDir": is_dir,
            "size": size,
            "mtime": mtime
        }));
    }
    items.sort_by(|a, b| {
        let da = a["isDir"].as_bool().unwrap_or(false);
        let db = b["isDir"].as_bool().unwrap_or(false);
        db.cmp(&da).then_with(|| {
            a["name"]
                .as_str()
                .unwrap_or("")
                .to_lowercase()
                .cmp(&b["name"].as_str().unwrap_or("").to_lowercase())
        })
    });
    Ok(json!({
        "currentPath": abs.display().to_string(),
        "parentPath": parent,
        "items": items
    }))
}

#[tauri::command]
fn local_mkdir(dir_path: String) -> Result<bool, String> {
    fs::create_dir_all(dir_path).map_err(|e| e.to_string())?;
    Ok(true)
}

#[tauri::command]
fn local_compress(dir: String, names: Vec<String>, archive_name: String) -> Result<bool, String> {
    let mut clean: String = archive_name
        .chars()
        .filter(|c| !['\\', '/', ':', '*', '?', '"', '<', '>', '|', '\0'].contains(c))
        .collect();
    if clean.is_empty() {
        clean = "archive.zip".into();
    }
    if !clean.to_lowercase().ends_with(".zip") {
        clean.push_str(".zip");
    }
    let st = Command::new("zip")
        .arg("-r")
        .arg("-q")
        .arg(&clean)
        .args(&names)
        .current_dir(&dir)
        .status()
        .map_err(|e| e.to_string())?;
    if !st.success() {
        return Err("Échec de la compression ZIP.".into());
    }
    Ok(true)
}

#[tauri::command]
fn local_extract(dir: String, file_name: String) -> Result<bool, String> {
    let st = if file_name.to_lowercase().ends_with(".zip") {
        Command::new("unzip")
            .args(["-o", "-q", &file_name])
            .current_dir(&dir)
            .status()
    } else {
        Command::new("tar")
            .args(["-xf", &file_name])
            .current_dir(&dir)
            .status()
    }
    .map_err(|e| e.to_string())?;
    if !st.success() {
        return Err("Échec de l'extraction.".into());
    }
    Ok(true)
}

// MARK: - SSH / SFTP / FTP / Terminal / Tunnels
#[tauri::command]
async fn ssh_connect(app: AppHandle, state: State<'_, AppState>, profile: Value) -> Result<Value, String> {
    let mut eng = state.engine.lock().await;
    eng.connect(&app, profile).await
}

#[tauri::command]
async fn ssh_disconnect(state: State<'_, AppState>) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.disconnect().await;
    Ok(true)
}

#[tauri::command]
async fn sftp_list(state: State<'_, AppState>, remote_path: String) -> Result<Value, String> {
    let mut eng = state.engine.lock().await;
    eng.list_remote(&remote_path).await
}

#[tauri::command]
async fn sftp_upload(state: State<'_, AppState>, local_path: String, remote_dir: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.upload_path(&local_path, &remote_dir).await
}

#[tauri::command]
async fn sftp_download(state: State<'_, AppState>, remote_path: String, is_dir: bool, local_dir: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.download_path(&remote_path, is_dir, &local_dir).await
}

#[tauri::command]
async fn sftp_mkdir(state: State<'_, AppState>, remote_path: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.mkdir_remote(&remote_path).await
}

#[tauri::command]
async fn sftp_rename(state: State<'_, AppState>, old_path: String, new_path: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.rename_remote(&old_path, &new_path).await
}

#[tauri::command]
async fn sftp_delete(state: State<'_, AppState>, remote_path: String, is_dir: bool) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.delete_remote(&remote_path, is_dir).await
}

#[tauri::command]
async fn sftp_read_text(state: State<'_, AppState>, remote_path: String) -> Result<Value, String> {
    let mut eng = state.engine.lock().await;
    let bytes = eng.read_remote_bytes(&remote_path).await?;
    let name = Path::new(&remote_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("file");
    Ok(json!({
        "name": name,
        "remotePath": remote_path,
        "content": String::from_utf8_lossy(&bytes).to_string()
    }))
}

#[tauri::command]
async fn sftp_write_text(state: State<'_, AppState>, remote_path: String, content: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.write_remote_bytes(&remote_path, content.as_bytes()).await?;
    Ok(true)
}

#[tauri::command]
async fn sftp_preview(state: State<'_, AppState>, remote_path: String) -> Result<Value, String> {
    let mut eng = state.engine.lock().await;
    let bytes = eng.read_remote_bytes(&remote_path).await?;
    let name = Path::new(&remote_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("file")
        .to_string();
    let lower = name.to_lowercase();
    if lower.ends_with(".png") || lower.ends_with(".jpg") || lower.ends_with(".jpeg") || lower.ends_with(".gif") || lower.ends_with(".webp") {
        let mime = if lower.ends_with(".png") { "image/png" } else if lower.ends_with(".gif") { "image/gif" } else if lower.ends_with(".webp") { "image/webp" } else { "image/jpeg" };
        return Ok(json!({ "kind": "image", "name": name, "dataUrl": format!("data:{};base64,{}", mime, B64.encode(&bytes)) }));
    }
    Ok(json!({ "kind": "text", "name": name, "content": String::from_utf8_lossy(&bytes).to_string() }))
}

#[tauri::command]
async fn sftp_edit(app: AppHandle, state: State<'_, AppState>, remote_path: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    let bytes = eng.read_remote_bytes(&remote_path).await?;
    let name = Path::new(&remote_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("edit.txt");
    if !is_safe_name(name) {
        return Err("Nom de fichier invalide.".into());
    }
    let tmp = std::env::temp_dir().join(format!("macvise_edit_{}", name));
    fs::write(&tmp, bytes).map_err(|e| e.to_string())?;
    let _ = app.opener().open_path(tmp.display().to_string(), None::<&str>);
    Ok(true)
}

#[tauri::command]
async fn ssh_telemetry(state: State<'_, AppState>) -> Result<Value, String> {
    let eng = state.engine.lock().await;
    eng.fetch_telemetry().await
}

#[tauri::command]
async fn ssh_exec_quick(state: State<'_, AppState>, cwd: String, command: String) -> Result<Value, String> {
    let eng = state.engine.lock().await;
    let safe_cwd = cwd.replace('\'', "'\\''");
    eng.exec_command(&format!("cd '{}' && {}", safe_cwd, command)).await
}

#[tauri::command]
async fn term_open(app: AppHandle, state: State<'_, AppState>, cols: u32, rows: u32) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    eng.open_shell(&app, cols, rows).await
}

#[tauri::command]
async fn term_write(state: State<'_, AppState>, data: String) -> Result<(), String> {
    let eng = state.engine.lock().await;
    if let Some(tx) = &eng.shell_tx {
        let _ = tx.send(ShellCmd::Write(data.into_bytes()));
    }
    Ok(())
}

#[tauri::command]
async fn term_resize(state: State<'_, AppState>, cols: u32, rows: u32) -> Result<(), String> {
    let eng = state.engine.lock().await;
    if let Some(tx) = &eng.shell_tx {
        let _ = tx.send(ShellCmd::Resize(cols, rows));
    }
    Ok(())
}

#[tauri::command]
async fn tunnel_start(state: State<'_, AppState>, cfg: Value) -> Result<Value, String> {
    let mut eng = state.engine.lock().await;
    eng.start_tunnel(cfg).await
}

#[tauri::command]
async fn tunnel_stop(state: State<'_, AppState>, id: String) -> Result<bool, String> {
    let mut eng = state.engine.lock().await;
    if let Some(t) = eng.tunnels.remove(&id) {
        t.abort.abort();
    }
    Ok(true)
}

#[tauri::command]
async fn tunnel_list(state: State<'_, AppState>) -> Result<Vec<Value>, String> {
    let eng = state.engine.lock().await;
    Ok(eng.tunnels.values().map(|t| t.info.clone()).collect())
}

fn main() {
    let store = MacViseStore::new();
    let engine = Arc::new(Mutex::new(NetEngine::new(store.clone())));

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .manage(AppState { store, engine })
        .invoke_handler(tauri::generate_handler![
            app_version,
            settings_get,
            settings_save,
            profiles_list,
            profiles_save,
            profiles_delete,
            profiles_update_bookmarks,
            profiles_import_ssh_config,
            keys_generate,
            vault_export,
            vault_import,
            dialog_pick_key,
            app_open_external,
            app_check_update,
            local_home,
            local_list,
            local_mkdir,
            local_compress,
            local_extract,
            ssh_connect,
            ssh_disconnect,
            sftp_list,
            sftp_upload,
            sftp_download,
            sftp_mkdir,
            sftp_rename,
            sftp_delete,
            sftp_read_text,
            sftp_write_text,
            sftp_preview,
            sftp_edit,
            ssh_telemetry,
            ssh_exec_quick,
            term_open,
            term_write,
            term_resize,
            tunnel_start,
            tunnel_stop,
            tunnel_list
        ])
        .run(tauri::generate_context!())
        .expect("Erreur au démarrage de MacVise Rust Beta");
}
