use crate::store::MacViseStore;
use russh::client::{self, AuthResult, Handle};
use russh::keys::{load_secret_key, PrivateKeyWithHashAlg, PublicKeyOrCertificate};
use russh::ChannelMsg;
use russh_sftp::client::SftpSession;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::path::Path;
use std::sync::Arc;
use suppaftp::tokio::{AsyncFtpStream, AsyncRustlsConnector, AsyncRustlsFtpStream};
use suppaftp::types::FileType;
use tauri::{AppHandle, Emitter};
use tokio::io::AsyncReadExt;
use tokio::net::TcpListener;
use tokio::sync::{mpsc, Mutex};
use uuid::Uuid;

pub fn is_safe_name(name: &str) -> bool {
    !name.is_empty()
        && name != "."
        && name != ".."
        && !name.contains('/')
        && !name.contains('\\')
        && !name.contains('\0')
}

fn sq(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

struct ClientHandler {
    host_id: String,
    store: MacViseStore,
    app: AppHandle,
}

impl client::Handler for ClientHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let mut hasher = Sha256::new();
        let key_bytes = server_public_key
            .public_key()
            .to_bytes()
            .unwrap_or_default();
        hasher.update(&key_bytes);
        let fp = hex::encode(hasher.finalize());
        match self.store.get_known_host(&self.host_id) {
            None => {
                self.store.save_known_host(&self.host_id, &fp);
                Ok(true)
            }
            Some(saved) if saved == fp => Ok(true),
            Some(_) => {
                let _ = self.app.emit(
                    "ssh:error",
                    format!(
                        "ALERTE SÉCURITÉ : La clé d'hôte de {} a changé ! Connexion bloquée.",
                        self.host_id
                    ),
                );
                Ok(false)
            }
        }
    }
}

pub enum ShellCmd {
    Write(Vec<u8>),
    Resize(u32, u32),
    Close,
}

pub struct TunnelEntry {
    pub id: String,
    pub info: Value,
    pub abort: tokio::task::AbortHandle,
}

pub enum FtpBackend {
    Plain(AsyncFtpStream),
    Tls(AsyncRustlsFtpStream),
}

pub struct NetEngine {
    pub store: MacViseStore,
    pub ssh: Option<Arc<Handle<ClientHandler>>>,
    pub sftp: Option<Arc<SftpSession>>,
    pub ftp: Option<FtpBackend>,
    pub protocol: String,
    pub active_profile: Option<Value>,
    pub shell_tx: Option<mpsc::UnboundedSender<ShellCmd>>,
    pub tunnels: HashMap<String, TunnelEntry>,
}

impl NetEngine {
    pub fn new(store: MacViseStore) -> Self {
        Self {
            store,
            ssh: None,
            sftp: None,
            ftp: None,
            protocol: "sftp".into(),
            active_profile: None,
            shell_tx: None,
            tunnels: HashMap::new(),
        }
    }

    pub fn log(app: &AppHandle, tag: &str, message: &str) {
        let secs = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let h = (secs / 3600) % 24;
        let m = (secs / 60) % 60;
        let s = secs % 60;
        let now = format!("{:02}:{:02}:{:02}", h, m, s);
        let _ = app.emit(
            "log:entry",
            json!({ "tag": tag, "message": message, "time": now }),
        );
    }

    pub async fn disconnect(&mut self) {
        if let Some(tx) = self.shell_tx.take() {
            let _ = tx.send(ShellCmd::Close);
        }
        for (_, t) in self.tunnels.drain() {
            t.abort.abort();
        }
        if let Some(mut ftp) = self.ftp.take() {
            match &mut ftp {
                FtpBackend::Plain(c) => {
                    let _ = c.quit().await;
                }
                FtpBackend::Tls(c) => {
                    let _ = c.quit().await;
                }
            }
        }
        self.sftp = None;
        if let Some(h) = self.ssh.take() {
            let _ = h.disconnect(russh::Disconnect::ByApplication, "", "en").await;
        }
        self.active_profile = None;
    }

    pub async fn connect(&mut self, app: &AppHandle, profile: Value) -> Result<Value, String> {
        self.disconnect().await;

        let host = profile
            .get("host")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        let username = profile
            .get("username")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        let proto = profile
            .get("protocol")
            .and_then(|v| v.as_str())
            .unwrap_or("sftp")
            .to_string();
        let default_port = if proto == "ftp" || proto == "ftps" { 21 } else { 22 };
        let port = profile
            .get("port")
            .and_then(|v| v.as_u64())
            .unwrap_or(default_port) as u16;
        let auth_method = profile
            .get("authMethod")
            .and_then(|v| v.as_str())
            .unwrap_or("password")
            .to_string();
        let key_path = profile
            .get("keyPath")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let prof_id = profile
            .get("id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();

        if host.is_empty() || username.is_empty() {
            return Err("Hôte et utilisateur requis.".into());
        }
        let jump_host = profile
            .get("jumpHost")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        if !jump_host.is_empty() {
            return Err("Serveur rebond (Jump Host) non encore supporté dans la Bêta Rust — utilisez la version stable pour les bastions.".into());
        }

        let mut secret = profile
            .get("password")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if secret.is_empty() && !prof_id.is_empty() {
            secret = self.store.get_profile_secret(&prof_id);
        }

        let name = profile
            .get("name")
            .and_then(|v| v.as_str())
            .filter(|s| !s.trim().is_empty())
            .map(|s| s.to_string())
            .unwrap_or_else(|| format!("{}@{}", username, host));

        self.protocol = proto.clone();

        // FTP / FTPS en 100% Rust (suppaftp + rustls)
        if proto == "ftp" || proto == "ftps" {
            let label = if proto == "ftps" { "FTPS (Rustls)" } else { "FTP (Rust)" };
            Self::log(app, label, &format!("Connexion à {}@{}:{}…", username, host, port));
            let addr = format!("{}:{}", host, port);
            let home_path: String;

            if proto == "ftps" {
                let mut stream = AsyncRustlsFtpStream::connect(&addr)
                    .await
                    .map_err(|e| format!("Échec connexion FTPS : {}", e))?;
                let mut root_store = rustls::RootCertStore::empty();
                root_store.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
                let tls_cfg = rustls::ClientConfig::builder_with_provider(Arc::new(
                    rustls::crypto::ring::default_provider(),
                ))
                .with_safe_default_protocol_versions()
                .map_err(|e| format!("Config TLS invalide : {}", e))?
                .with_root_certificates(root_store)
                .with_no_client_auth();
                let connector = AsyncRustlsConnector::from(suppaftp::tokio_rustls::TlsConnector::from(Arc::new(tls_cfg)));
                stream = stream
                    .into_secure(connector, &host)
                    .await
                    .map_err(|e| format!("Échec TLS FTPS : {}", e))?;
                stream
                    .login(&username, &secret)
                    .await
                    .map_err(|e| format!("Authentification FTPS refusée : {}", e))?;
                let _ = stream.transfer_type(FileType::Binary).await;
                home_path = stream.pwd().await.unwrap_or_else(|_| "/".into());
                self.ftp = Some(FtpBackend::Tls(stream));
            } else {
                let mut stream = AsyncFtpStream::connect(&addr)
                    .await
                    .map_err(|e| format!("Échec connexion FTP : {}", e))?;
                stream
                    .login(&username, &secret)
                    .await
                    .map_err(|e| format!("Authentification FTP refusée : {}", e))?;
                let _ = stream.transfer_type(FileType::Binary).await;
                home_path = stream.pwd().await.unwrap_or_else(|_| "/".into());
                self.ftp = Some(FtpBackend::Plain(stream));
            }

            let active = json!({
                "id": prof_id, "name": name, "host": host, "port": port, "username": username, "protocol": proto
            });
            self.active_profile = Some(active.clone());
            Self::log(app, label, &format!("Connecté ! Dossier initial : {}", home_path));
            return Ok(json!({ "profile": active, "homePath": home_path }));
        }

        // SSH / SFTP en 100% Rust (russh + russh-sftp)
        Self::log(app, "SSH (Rust)", &format!("Connexion à {}@{}:{}…", username, host, port));
        let config = Arc::new(client::Config {
            keepalive_interval: Some(std::time::Duration::from_secs(15)),
            ..Default::default()
        });
        let handler = ClientHandler {
            host_id: format!("{}:{}", host, port),
            store: self.store.clone(),
            app: app.clone(),
        };
        let mut session = client::connect(config, (host.as_str(), port), handler)
            .await
            .map_err(|e| format!("Connexion SSH impossible : {}", e))?;

        let auth_ok = if auth_method == "key" && !key_path.is_empty() {
            let expanded = if key_path.starts_with("~/") {
                dirs::home_dir()
                    .unwrap_or_default()
                    .join(&key_path[2..])
            } else {
                Path::new(&key_path).to_path_buf()
            };
            let pass = if secret.is_empty() { None } else { Some(secret.as_str()) };
            let kp = load_secret_key(&expanded, pass)
                .map_err(|e| format!("Impossible de lire la clé privée : {}", e))?;
            let best_hash = session
                .best_supported_rsa_hash()
                .await
                .ok()
                .flatten()
                .flatten();
            let res = session
                .authenticate_publickey(&username, PrivateKeyWithHashAlg::new(Arc::new(kp), best_hash))
                .await
                .map_err(|e| format!("Auth clé SSH échouée : {}", e))?;
            matches!(res, AuthResult::Success)
        } else {
            let pw_ok = matches!(
                session.authenticate_password(&username, &secret).await,
                Ok(AuthResult::Success)
            );
            if pw_ok {
                true
            } else {
                // Repli keyboard-interactive (OVH SFTP)
                use russh::client::KeyboardInteractiveAuthResponse;
                match session.authenticate_keyboard_interactive_start(&username, None).await {
                    Ok(KeyboardInteractiveAuthResponse::Success) => true,
                    Ok(KeyboardInteractiveAuthResponse::InfoRequest { prompts, .. }) => {
                        let answers = vec![secret.clone(); prompts.len()];
                        matches!(
                            session.authenticate_keyboard_interactive_respond(answers).await,
                            Ok(KeyboardInteractiveAuthResponse::Success)
                        )
                    }
                    _ => false,
                }
            }
        };

        if !auth_ok {
            return Err("Authentification SSH refusée (mot de passe ou clé invalide).".into());
        }

        let channel = session
            .channel_open_session()
            .await
            .map_err(|e| format!("Ouverture canal SFTP échouée : {}", e))?;
        channel
            .request_subsystem(true, "sftp")
            .await
            .map_err(|e| format!("Sous-système SFTP refusé : {}", e))?;
        let sftp = SftpSession::new(channel.into_stream())
            .await
            .map_err(|e| format!("Initialisation SFTP échouée : {}", e))?;

        let home_path = sftp
            .canonicalize(".")
            .await
            .unwrap_or_else(|_| "/".into());

        self.ssh = Some(Arc::new(session));
        self.sftp = Some(Arc::new(sftp));
        let active = json!({
            "id": prof_id, "name": name, "host": host, "port": port, "username": username, "protocol": "sftp"
        });
        self.active_profile = Some(active.clone());
        Self::log(app, "SSH (Rust)", &format!("Connecté ! Dossier initial : {}", home_path));
        Ok(json!({ "profile": active, "homePath": home_path }))
    }

    pub async fn exec_command(&self, cmd: &str) -> Result<Value, String> {
        let ssh = self.ssh.as_ref().ok_or("SSH non connecté (indisponible en FTP).")?;
        let mut ch = ssh
            .channel_open_session()
            .await
            .map_err(|e| e.to_string())?;
        ch.exec(true, cmd).await.map_err(|e| e.to_string())?;
        let mut stdout = Vec::new();
        let mut stderr = Vec::new();
        let mut code: u32 = 0;
        while let Some(msg) = ch.wait().await {
            match msg {
                ChannelMsg::Data { data } => stdout.extend_from_slice(&data),
                ChannelMsg::ExtendedData { data, .. } => stderr.extend_from_slice(&data),
                ChannelMsg::ExitStatus { exit_status } => code = exit_status,
                _ => {}
            }
        }
        Ok(json!({
            "stdout": String::from_utf8_lossy(&stdout).to_string(),
            "stderr": String::from_utf8_lossy(&stderr).to_string(),
            "code": code
        }))
    }

    pub async fn list_remote(&mut self, remote_path: &str) -> Result<Value, String> {
        let target = if remote_path.trim().is_empty() { "/" } else { remote_path.trim() };
        if let Some(ftp) = &mut self.ftp {
            let lines = match ftp {
                FtpBackend::Plain(c) => c.list(Some(target)).await,
                FtpBackend::Tls(c) => c.list(Some(target)).await,
            }
            .map_err(|e| format!("Erreur listing FTP : {}", e))?;

            let mut items = Vec::new();
            for line in lines {
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() < 9 {
                    continue;
                }
                let perms = parts[0];
                let size: u64 = parts[4].parse().unwrap_or(0);
                let name = parts[8..].join(" ");
                if !is_safe_name(&name) {
                    continue;
                }
                let is_dir = perms.starts_with('d');
                let full = if target == "/" {
                    format!("/{}", name)
                } else {
                    format!("{}/{}", target.trim_end_matches('/'), name)
                };
                items.push(json!({
                    "name": name, "path": full, "isDir": is_dir, "size": size, "mtime": 0, "perms": perms
                }));
            }
            items.sort_by(|a, b| {
                let da = a["isDir"].as_bool().unwrap_or(false);
                let db = b["isDir"].as_bool().unwrap_or(false);
                db.cmp(&da).then_with(|| {
                    a["name"].as_str().unwrap_or("").to_lowercase().cmp(&b["name"].as_str().unwrap_or("").to_lowercase())
                })
            });
            return Ok(json!({ "currentPath": target, "items": items }));
        }

        let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
        let entries = sftp
            .read_dir(target)
            .await
            .map_err(|e| format!("Erreur listing SFTP : {}", e))?;
        let mut items = Vec::new();
        for entry in entries {
            let name = entry.file_name();
            if !is_safe_name(&name) {
                continue;
            }
            let meta = entry.metadata();
            let is_dir = meta.is_dir();
            let size = meta.size.unwrap_or(0);
            let mtime = (meta.mtime.unwrap_or(0) as u64) * 1000;
            let full = if target == "/" {
                format!("/{}", name)
            } else {
                format!("{}/{}", target.trim_end_matches('/'), name)
            };
            items.push(json!({
                "name": name, "path": full, "isDir": is_dir, "size": size, "mtime": mtime, "perms": ""
            }));
        }
        items.sort_by(|a, b| {
            let da = a["isDir"].as_bool().unwrap_or(false);
            let db = b["isDir"].as_bool().unwrap_or(false);
            db.cmp(&da).then_with(|| {
                a["name"].as_str().unwrap_or("").to_lowercase().cmp(&b["name"].as_str().unwrap_or("").to_lowercase())
            })
        });
        Ok(json!({ "currentPath": target, "items": items }))
    }

    pub async fn read_remote_bytes(&mut self, remote_path: &str) -> Result<Vec<u8>, String> {
        if let Some(ftp) = &mut self.ftp {
            let mut buf = Vec::new();
            match ftp {
                FtpBackend::Plain(c) => {
                    let mut stream = c.retr_as_stream(remote_path).await.map_err(|e| format!("Lecture FTP échouée : {}", e))?;
                    stream.read_to_end(&mut buf).await.map_err(|e| e.to_string())?;
                    stream.finish().await.map_err(|e| e.to_string())?;
                }
                FtpBackend::Tls(c) => {
                    let mut stream = c.retr_as_stream(remote_path).await.map_err(|e| format!("Lecture FTPS échouée : {}", e))?;
                    stream.read_to_end(&mut buf).await.map_err(|e| e.to_string())?;
                    stream.finish().await.map_err(|e| e.to_string())?;
                }
            }
            return Ok(buf);
        }
        let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
        sftp.read(remote_path)
            .await
            .map_err(|e| format!("Lecture SFTP échouée : {}", e))
    }

    pub async fn write_remote_bytes(&mut self, remote_path: &str, data: &[u8]) -> Result<(), String> {
        if let Some(ftp) = &mut self.ftp {
            let mut reader = data;
            match ftp {
                FtpBackend::Plain(c) => c.put_file(remote_path, &mut reader).await,
                FtpBackend::Tls(c) => c.put_file(remote_path, &mut reader).await,
            }
            .map_err(|e| format!("Écriture FTP échouée : {}", e))?;
            return Ok(());
        }
        let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
        sftp.write(remote_path, data)
            .await
            .map_err(|e| format!("Écriture SFTP échouée : {}", e))
    }

    pub async fn mkdir_remote(&mut self, remote_path: &str) -> Result<bool, String> {
        if let Some(ftp) = &mut self.ftp {
            match ftp {
                FtpBackend::Plain(c) => c.mkdir(remote_path).await,
                FtpBackend::Tls(c) => c.mkdir(remote_path).await,
            }
            .map_err(|e| e.to_string())?;
            return Ok(true);
        }
        let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
        sftp.create_dir(remote_path).await.map_err(|e| e.to_string())?;
        Ok(true)
    }

    pub async fn rename_remote(&mut self, old_path: &str, new_path: &str) -> Result<bool, String> {
        if let Some(ftp) = &mut self.ftp {
            match ftp {
                FtpBackend::Plain(c) => c.rename(old_path, new_path).await,
                FtpBackend::Tls(c) => c.rename(old_path, new_path).await,
            }
            .map_err(|e| e.to_string())?;
            return Ok(true);
        }
        let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
        sftp.rename(old_path, new_path).await.map_err(|e| e.to_string())?;
        Ok(true)
    }

    pub async fn delete_remote(&mut self, remote_path: &str, is_dir: bool) -> Result<bool, String> {
        if !is_dir {
            if let Some(ftp) = &mut self.ftp {
                match ftp {
                    FtpBackend::Plain(c) => c.rm(remote_path).await,
                    FtpBackend::Tls(c) => c.rm(remote_path).await,
                }
                .map_err(|e| e.to_string())?;
                return Ok(true);
            }
            let sftp = self.sftp.as_ref().ok_or("Non connecté")?;
            sftp.remove_file(remote_path).await.map_err(|e| e.to_string())?;
            return Ok(true);
        }

        // Suppression récursive de dossier (FTP & SFTP)
        if let Some(_) = &self.ssh {
            if let Ok(res) = self.exec_command(&format!("rm -rf {}", sq(remote_path))).await {
                if res["code"].as_u64() == Some(0) {
                    return Ok(true);
                }
            }
        }
        let mut stack = vec![remote_path.to_string()];
        let mut dirs_to_remove = vec![remote_path.to_string()];
        while let Some(cur) = stack.pop() {
            if let Ok(listed) = self.list_remote(&cur).await {
                if let Some(arr) = listed["items"].as_array() {
                    for it in arr {
                        let p = it["path"].as_str().unwrap_or("").to_string();
                        let d = it["isDir"].as_bool().unwrap_or(false);
                        if d {
                            stack.push(p.clone());
                            dirs_to_remove.push(p);
                        } else if let Some(ftp) = &mut self.ftp {
                            let _ = match ftp {
                                FtpBackend::Plain(c) => c.rm(&p).await,
                                FtpBackend::Tls(c) => c.rm(&p).await,
                            };
                        } else if let Some(sftp) = &self.sftp {
                            let _ = sftp.remove_file(&p).await;
                        }
                    }
                }
            }
        }
        for d in dirs_to_remove.into_iter().rev() {
            if let Some(ftp) = &mut self.ftp {
                match ftp {
                    FtpBackend::Plain(c) => c.rmdir(&d).await,
                    FtpBackend::Tls(c) => c.rmdir(&d).await,
                }
                .map_err(|e| e.to_string())?;
            } else if let Some(sftp) = &self.sftp {
                sftp.remove_dir(&d).await.map_err(|e| e.to_string())?;
            }
        }
        Ok(true)
    }

    pub async fn upload_path(&mut self, local_path: &str, remote_dir: &str) -> Result<bool, String> {
        let lp = Path::new(local_path);
        // H1 : ignorer les liens symboliques pour éviter toute exfiltration
        if let Ok(meta) = fs::symlink_metadata(lp) {
            if meta.file_type().is_symlink() {
                return Ok(true);
            }
        }
        let name = lp
            .file_name()
            .and_then(|s| s.to_str())
            .ok_or("Nom de fichier invalide")?;
        if !is_safe_name(name) {
            return Err("Nom de fichier refusé par sécurité.".into());
        }
        let target = if remote_dir == "/" {
            format!("/{}", name)
        } else {
            format!("{}/{}", remote_dir.trim_end_matches('/'), name)
        };
        if lp.is_dir() {
            let _ = self.mkdir_remote(&target).await;
            let entries = fs::read_dir(lp).map_err(|e| e.to_string())?;
            for ent in entries.flatten() {
                let child = ent.path();
                Box::pin(self.upload_path(child.to_str().unwrap_or(""), &target)).await?;
            }
            return Ok(true);
        }
        let data = fs::read(lp).map_err(|e| e.to_string())?;
        self.write_remote_bytes(&target, &data).await?;
        Ok(true)
    }

    pub async fn download_path(&mut self, remote_path: &str, is_dir: bool, local_dir: &str) -> Result<bool, String> {
        let name = remote_path
            .trim_end_matches('/')
            .rsplit('/')
            .next()
            .unwrap_or("file");
        if !is_safe_name(name) {
            return Err("Nom de fichier distant refusé par sécurité.".into());
        }
        let dest = Path::new(local_dir).join(name);
        if is_dir {
            fs::create_dir_all(&dest).map_err(|e| e.to_string())?;
            let listed = self.list_remote(remote_path).await?;
            if let Some(arr) = listed["items"].as_array() {
                for it in arr {
                    let cp = it["path"].as_str().unwrap_or("");
                    let cd = it["isDir"].as_bool().unwrap_or(false);
                    Box::pin(self.download_path(cp, cd, dest.to_str().unwrap_or(""))).await?;
                }
            }
            return Ok(true);
        }
        let data = self.read_remote_bytes(remote_path).await?;
        fs::write(&dest, data).map_err(|e| e.to_string())?;
        Ok(true)
    }

    pub async fn open_shell(&mut self, app: &AppHandle, cols: u32, rows: u32) -> Result<bool, String> {
        if let Some(tx) = self.shell_tx.take() {
            let _ = tx.send(ShellCmd::Close);
        }
        let ssh = self.ssh.as_ref().ok_or("Terminal SSH indisponible en mode FTP/FTPS.")?;
        let mut ch = ssh
            .channel_open_session()
            .await
            .map_err(|e| e.to_string())?;
        ch.request_pty(false, "xterm-256color", cols, rows, 0, 0, &[])
            .await
            .map_err(|e| e.to_string())?;
        ch.request_shell(false).await.map_err(|e| e.to_string())?;

        let (tx, mut rx) = mpsc::unbounded_channel::<ShellCmd>();
        self.shell_tx = Some(tx);
        let app_clone = app.clone();

        tokio::spawn(async move {
            loop {
                tokio::select! {
                    Some(cmd) = rx.recv() => {
                        match cmd {
                            ShellCmd::Write(bytes) => { let _ = ch.data(&bytes[..]).await; }
                            ShellCmd::Resize(c, r) => { let _ = ch.window_change(c, r, 0, 0).await; }
                            ShellCmd::Close => { let _ = ch.eof().await; break; }
                        }
                    }
                    msg = ch.wait() => {
                        match msg {
                            Some(ChannelMsg::Data { data }) => {
                                let _ = app_clone.emit("term:data", String::from_utf8_lossy(&data).to_string());
                            }
                            Some(ChannelMsg::ExtendedData { data, .. }) => {
                                let _ = app_clone.emit("term:data", String::from_utf8_lossy(&data).to_string());
                            }
                            None | Some(ChannelMsg::Eof) | Some(ChannelMsg::Close) => {
                                let _ = app_clone.emit("term:data", "\r\n\x1b[33m[Session terminal fermée]\x1b[0m\r\n");
                                break;
                            }
                            _ => {}
                        }
                    }
                }
            }
        });
        Ok(true)
    }

    pub async fn start_tunnel(&mut self, cfg: Value) -> Result<Vec<Value>, String> {
        let ssh = self.ssh.as_ref().ok_or("Tunnels SSH indisponibles en mode FTP.")?.clone();
        let t_type = cfg["type"].as_str().unwrap_or("local");
        if t_type != "local" {
            return Err(format!("Le type de tunnel « {} » n'est pas encore supporté dans la Bêta Rust (seul le tunnel local -L est actif).", t_type));
        }
        let local_port = cfg["localPort"].as_u64().unwrap_or(8080) as u16;
        let remote_host = cfg["remoteHost"].as_str().unwrap_or("127.0.0.1").to_string();
        let remote_port = cfg["remotePort"].as_u64().unwrap_or(80) as u16;
        let label = cfg["name"]
            .as_str()
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .unwrap_or_else(|| format!("127.0.0.1:{} → {}:{}", local_port, remote_host, remote_port));

        let listener = TcpListener::bind(("127.0.0.1", local_port))
            .await
            .map_err(|e| format!("Impossible d'écouter sur 127.0.0.1:{} : {}", local_port, e))?;

        let id = Uuid::new_v4().to_string();
        let rh = remote_host.clone();
        let handle = tokio::spawn(async move {
            while let Ok((mut sock, peer)) = listener.accept().await {
                let ssh_c = ssh.clone();
                let rh_c = rh.clone();
                tokio::spawn(async move {
                    if let Ok(ch) = ssh_c
                        .channel_open_direct_tcpip(&rh_c, remote_port as u32, "127.0.0.1", peer.port() as u32)
                        .await
                    {
                        let mut stream = ch.into_stream();
                        let _ = tokio::io::copy_bidirectional(&mut sock, &mut stream).await;
                    }
                });
            }
        });

        let info = json!({
            "id": id,
            "name": label,
            "type": "local",
            "localPort": local_port,
            "remoteHost": remote_host,
            "remotePort": remote_port,
            "active": true
        });
        self.tunnels.insert(
            id,
            TunnelEntry {
                id: info["id"].as_str().unwrap_or("").to_string(),
                info: info.clone(),
                abort: handle.abort_handle(),
            },
        );
        Ok(self.tunnels.values().map(|t| t.info.clone()).collect())
    }

    pub async fn install_public_key(&self, public_key: &str) -> Result<Value, String> {
        if self.ssh.is_none() {
            return Err("Connectez-vous d'abord en SSH à un serveur.".into());
        }
        let clean = public_key.trim();
        if !clean.starts_with("ssh-") || clean.contains('\n') || clean.contains('\r') {
            return Err("Clé publique SSH invalide.".into());
        }
        let quoted = sq(clean);
        let cmd = format!(
            "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && (grep -qxF {q} ~/.ssh/authorized_keys || printf '\\n%s\\n' {q} >> ~/.ssh/authorized_keys)",
            q = quoted
        );
        let res = self.exec_command(&cmd).await?;
        if res["code"].as_u64().unwrap_or(1) != 0 {
            return Err(format!("Échec installation clé : {}", res["stderr"].as_str().unwrap_or("")));
        }
        Ok(json!({ "success": true }))
    }

    pub async fn fetch_telemetry(&self) -> Result<Value, String> {
        let cmd = r#"H=$(hostname -s 2>/dev/null || echo server); L=$(cat /proc/loadavg 2>/dev/null | awk '{print $1}' || echo "—"); R=$(free -m 2>/dev/null | awk 'NR==2{printf "%s/%s Mo|%.0f", $3, $2, ($2>0?($3*100/$2):0)}' || echo "—|0"); D=$(df -h / 2>/dev/null | awk 'NR==2{gsub("%","",$5); printf "%s/%s|%s", $3, $2, $5}' || echo "—|0"); U=$(uptime -p 2>/dev/null || echo "—"); printf '%s\t%s\t%s\t%s\t%s\n' "$H" "$L" "$R" "$D" "$U""#;
        let out = self.exec_command(cmd).await?;
        let line = out["stdout"].as_str().unwrap_or("").trim();
        let parts: Vec<&str> = line.split('\t').collect();
        let ram_parts: Vec<&str> = parts.get(2).copied().unwrap_or("—|0").split('|').collect();
        let disk_parts: Vec<&str> = parts.get(3).copied().unwrap_or("—|0").split('|').collect();
        let ram_pct = ram_parts.get(1).and_then(|s| s.parse::<u32>().ok()).unwrap_or(0);
        let disk_pct = disk_parts.get(1).and_then(|s| s.parse::<u32>().ok()).unwrap_or(0);
        let cpu_load = parts.get(1).copied().unwrap_or("—");
        Ok(json!({
            "hostname": parts.first().copied().unwrap_or("Serveur"),
            "cpuLoad": cpu_load,
            "load": cpu_load,
            "ramText": ram_parts.first().copied().unwrap_or("—"),
            "ramPercent": ram_pct,
            "ramPct": ram_pct,
            "diskText": disk_parts.first().copied().unwrap_or("—"),
            "diskPercent": disk_pct,
            "diskPct": disk_pct,
            "uptime": parts.get(4).copied().unwrap_or("—")
        }))
    }
}

pub type SharedEngine = Arc<Mutex<NetEngine>>;
