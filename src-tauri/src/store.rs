use aes_gcm::{
    aead::{Aead, KeyInit},
    Aes256Gcm, Nonce,
};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use pbkdf2::pbkdf2_hmac;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::Sha256;
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MacViseStore {
    pub dir: PathBuf,
}

impl MacViseStore {
    pub fn new() -> Self {
        let base = dirs::config_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("MacViseRustBeta");
        let _ = fs::create_dir_all(&base);
        Self { dir: base }
    }

    fn settings_file(&self) -> PathBuf {
        self.dir.join("settings.json")
    }
    fn profiles_file(&self) -> PathBuf {
        self.dir.join("profiles.json")
    }
    fn known_hosts_file(&self) -> PathBuf {
        self.dir.join("known_hosts.json")
    }
    fn key_file(&self) -> PathBuf {
        self.dir.join(".vault_key")
    }

    fn write_secure(&self, path: &Path, content: &str) -> Result<(), String> {
        fs::write(path, content).map_err(|e| e.to_string())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }

    fn local_key(&self) -> [u8; 32] {
        if let Ok(hex_str) = fs::read_to_string(self.key_file()) {
            if let Ok(bytes) = hex::decode(hex_str.trim()) {
                if bytes.len() == 32 {
                    let mut out = [0u8; 32];
                    out.copy_from_slice(&bytes);
                    return out;
                }
            }
        }
        let mut key = [0u8; 32];
        rand::thread_rng().fill_bytes(&mut key);
        let _ = self.write_secure(&self.key_file(), &hex::encode(key));
        key
    }

    pub fn encrypt_secret(&self, plain: &str) -> String {
        if plain.is_empty() {
            return String::new();
        }
        let key = self.local_key();
        let cipher = Aes256Gcm::new_from_slice(&key).expect("AES key");
        let mut iv = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut iv);
        let nonce = Nonce::from_slice(&iv);
        let ct = cipher.encrypt(nonce, plain.as_bytes()).unwrap_or_default();
        let mut buf = Vec::with_capacity(12 + ct.len());
        buf.extend_from_slice(&iv);
        buf.extend_from_slice(&ct);
        format!("aes:{}", B64.encode(buf))
    }

    pub fn decrypt_secret(&self, stored: &str) -> String {
        if !stored.starts_with("aes:") {
            return String::new();
        }
        let raw = match B64.decode(&stored[4..]) {
            Ok(b) if b.len() > 12 => b,
            _ => return String::new(),
        };
        let key = self.local_key();
        let cipher = Aes256Gcm::new_from_slice(&key).expect("AES key");
        let nonce = Nonce::from_slice(&raw[..12]);
        match cipher.decrypt(nonce, &raw[12..]) {
            Ok(pt) => String::from_utf8(pt).unwrap_or_default(),
            Err(_) => String::new(),
        }
    }

    pub fn get_settings(&self) -> Value {
        let user = std::env::var("USER")
            .or_else(|_| std::env::var("USERNAME"))
            .unwrap_or_else(|_| "Utilisateur".into());
        let mut defaults = json!({
            "theme": "obsidian",
            "appearance": "dark",
            "language": "fr",
            "applyThemeToWholeApp": true,
            "secretThemesUnlocked": false,
            "hasCompletedOnboarding": false,
            "autoUpdateEnabled": true,
            "concurrency": 2,
            "conflictPolicy": "overwrite",
            "chatNickname": user,
            "clientId": Uuid::new_v4().to_string().chars().take(12).collect::<String>(),
            "snippets": [
                { "name": "Espace disque (df -h)", "command": "df -h" },
                { "name": "RAM & Uptime", "command": "free -h && uptime" },
                { "name": "Conteneurs Docker", "command": "docker ps -a" },
                { "name": "Ports ouverts", "command": "ss -tulnp" },
                { "name": "Logs système", "command": "tail -n 50 /var/log/syslog 2>/dev/null || journalctl -n 50 --no-pager" }
            ]
        });
        if let Ok(txt) = fs::read_to_string(self.settings_file()) {
            if let Ok(Value::Object(saved)) = serde_json::from_str::<Value>(&txt) {
                if let Value::Object(ref mut def_map) = defaults {
                    for (k, v) in saved {
                        def_map.insert(k, v);
                    }
                }
            }
        } else {
            let _ = self.write_secure(
                &self.settings_file(),
                &serde_json::to_string_pretty(&defaults).unwrap_or_default(),
            );
        }
        defaults
    }

    pub fn save_settings(&self, partial: Value) -> Value {
        let mut cur = self.get_settings();
        if let (Value::Object(ref mut map), Value::Object(patch)) = (&mut cur, partial) {
            for (k, v) in patch {
                map.insert(k, v);
            }
        }
        let _ = self.write_secure(
            &self.settings_file(),
            &serde_json::to_string_pretty(&cur).unwrap_or_default(),
        );
        cur
    }

    fn read_raw_profiles(&self) -> Vec<Value> {
        fs::read_to_string(self.profiles_file())
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    fn write_raw_profiles(&self, list: &[Value]) {
        let _ = self.write_secure(
            &self.profiles_file(),
            &serde_json::to_string_pretty(list).unwrap_or_default(),
        );
    }

    pub fn get_profiles(&self) -> Vec<Value> {
        self.read_raw_profiles()
            .into_iter()
            .map(|mut p| {
                if let Value::Object(ref mut map) = p {
                    let has_pw = map
                        .get("encryptedPassword")
                        .and_then(|v| v.as_str())
                        .map(|s| !s.is_empty())
                        .unwrap_or(false);
                    map.remove("encryptedPassword");
                    map.insert("hasSavedPassword".into(), json!(has_pw));
                }
                p
            })
            .collect()
    }

    pub fn get_profile_secret(&self, id: &str) -> String {
        for p in self.read_raw_profiles() {
            if p.get("id").and_then(|v| v.as_str()) == Some(id) {
                if let Some(enc) = p.get("encryptedPassword").and_then(|v| v.as_str()) {
                    return self.decrypt_secret(enc);
                }
            }
        }
        String::new()
    }

    pub fn save_profile(&self, profile: Value) -> Vec<Value> {
        let mut list = self.read_raw_profiles();
        let id = profile
            .get("id")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .unwrap_or_else(|| Uuid::new_v4().to_string());

        let existing_enc = list
            .iter()
            .find(|x| x.get("id").and_then(|v| v.as_str()) == Some(id.as_str()))
            .and_then(|x| x.get("encryptedPassword"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();

        let remember = profile
            .get("rememberPassword")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let plain_pw = profile
            .get("password")
            .and_then(|v| v.as_str())
            .unwrap_or("");

        let encrypted_pw = if remember {
            if !plain_pw.is_empty() {
                self.encrypt_secret(plain_pw)
            } else {
                existing_enc
            }
        } else {
            String::new()
        };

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
        let name = profile
            .get("name")
            .and_then(|v| v.as_str())
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| format!("{}@{}", username, host));

        let record = json!({
            "id": id,
            "name": name,
            "host": host,
            "port": profile.get("port").and_then(|v| v.as_u64()).unwrap_or(22),
            "username": username,
            "protocol": profile.get("protocol").and_then(|v| v.as_str()).unwrap_or("sftp"),
            "authMethod": profile.get("authMethod").and_then(|v| v.as_str()).unwrap_or("password"),
            "keyPath": profile.get("keyPath").and_then(|v| v.as_str()).unwrap_or(""),
            "jumpHost": profile.get("jumpHost").and_then(|v| v.as_str()).unwrap_or(""),
            "color": profile.get("color").and_then(|v| v.as_str()).unwrap_or("#3ecf8e"),
            "rememberPassword": remember,
            "encryptedPassword": encrypted_pw,
            "bookmarks": profile.get("bookmarks").cloned().unwrap_or_else(|| json!([]))
        });

        if let Some(pos) = list
            .iter()
            .position(|x| x.get("id").and_then(|v| v.as_str()) == Some(id.as_str()))
        {
            list[pos] = record;
        } else {
            list.push(record);
        }
        self.write_raw_profiles(&list);
        self.get_profiles()
    }

    pub fn delete_profile(&self, id: &str) -> Vec<Value> {
        let list: Vec<Value> = self
            .read_raw_profiles()
            .into_iter()
            .filter(|x| x.get("id").and_then(|v| v.as_str()) != Some(id))
            .collect();
        self.write_raw_profiles(&list);
        self.get_profiles()
    }

    pub fn update_bookmarks(&self, id: &str, bookmarks: Value) -> Vec<Value> {
        let mut list = self.read_raw_profiles();
        for p in &mut list {
            if p.get("id").and_then(|v| v.as_str()) == Some(id) {
                if let Value::Object(ref mut m) = p {
                    m.insert("bookmarks".into(), bookmarks.clone());
                }
            }
        }
        self.write_raw_profiles(&list);
        self.get_profiles()
    }

    pub fn get_known_host(&self, host_id: &str) -> Option<String> {
        let map: HashMap<String, String> = fs::read_to_string(self.known_hosts_file())
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        map.get(host_id).cloned()
    }

    pub fn save_known_host(&self, host_id: &str, fingerprint: &str) {
        let mut map: HashMap<String, String> = fs::read_to_string(self.known_hosts_file())
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        map.insert(host_id.to_string(), fingerprint.to_string());
        let _ = self.write_secure(
            &self.known_hosts_file(),
            &serde_json::to_string_pretty(&map).unwrap_or_default(),
        );
    }

    pub fn export_vault(&self, passphrase: &str) -> Result<String, String> {
        if passphrase.len() < 12 {
            return Err("Phrase secrète trop courte (12 caractères min).".into());
        }
        let mut plain_profiles = Vec::new();
        for mut p in self.read_raw_profiles() {
            if let Value::Object(ref mut m) = p {
                let enc = m
                    .remove("encryptedPassword")
                    .and_then(|v| v.as_str().map(|s| s.to_string()))
                    .unwrap_or_default();
                let pw = self.decrypt_secret(&enc);
                m.insert("password".into(), json!(pw));
            }
            plain_profiles.push(p);
        }
        let payload = serde_json::to_vec(&json!({ "version": 1, "profiles": plain_profiles }))
            .map_err(|e| e.to_string())?;

        let mut salt = [0u8; 16];
        let mut iv = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut salt);
        rand::thread_rng().fill_bytes(&mut iv);
        let mut key = [0u8; 32];
        pbkdf2_hmac::<Sha256>(passphrase.as_bytes(), &salt, 600_000, &mut key);
        let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| e.to_string())?;
        let ct = cipher
            .encrypt(Nonce::from_slice(&iv), payload.as_ref())
            .map_err(|e| e.to_string())?;

        serde_json::to_string_pretty(&json!({
            "format": "macvise-vault-v1",
            "iterations": 600_000,
            "salt": B64.encode(salt),
            "iv": B64.encode(iv),
            "data": B64.encode(ct)
        }))
        .map_err(|e| e.to_string())
    }

    pub fn import_vault(&self, raw: &str, passphrase: &str) -> Result<Value, String> {
        let obj: Value = serde_json::from_str(raw).map_err(|_| "Fichier .macvise invalide.")?;
        let salt = B64
            .decode(obj.get("salt").and_then(|v| v.as_str()).unwrap_or(""))
            .map_err(|_| "Salt invalide")?;
        let iv = B64
            .decode(obj.get("iv").and_then(|v| v.as_str()).unwrap_or(""))
            .map_err(|_| "IV invalide")?;
        let data = B64
            .decode(obj.get("data").and_then(|v| v.as_str()).unwrap_or(""))
            .map_err(|_| "Données invalides")?;
        let iters = obj.get("iterations").and_then(|v| v.as_u64()).unwrap_or(100_000).max(10_000) as u32;

        let mut key = [0u8; 32];
        pbkdf2_hmac::<Sha256>(passphrase.as_bytes(), &salt, iters, &mut key);
        let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| e.to_string())?;
        let pt = cipher
            .decrypt(Nonce::from_slice(&iv), data.as_ref())
            .map_err(|_| "Mot de passe du coffre-fort incorrect.")?;
        let parsed: Value = serde_json::from_slice(&pt).map_err(|_| "Contenu corrompu.")?;
        let items = parsed
            .get("profiles")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut added = 0;
        for p in items {
            self.save_profile(p);
            added += 1;
        }
        Ok(json!({ "added": added, "profiles": self.get_profiles() }))
    }

    pub fn import_ssh_config(&self) -> Value {
        let cfg = dirs::home_dir()
            .unwrap_or_default()
            .join(".ssh")
            .join("config");
        let text = match fs::read_to_string(&cfg) {
            Ok(t) => t,
            Err(_) => return json!({ "added": 0, "profiles": self.get_profiles() }),
        };
        let mut added = 0;
        let mut cur_alias = String::new();
        let mut cur_host = String::new();
        let mut cur_user = String::new();
        let mut cur_port: u64 = 22;
        let mut cur_key = String::new();

        let flush = |alias: &str, host: &str, user: &str, port: u64, key: &str, added: &mut i32| {
            if !host.is_empty() && !alias.contains('*') {
                self.save_profile(json!({
                    "name": if alias.is_empty() { host } else { alias },
                    "host": host,
                    "port": port,
                    "username": if user.is_empty() { "root" } else { user },
                    "protocol": "sftp",
                    "authMethod": if key.is_empty() { "password" } else { "key" },
                    "keyPath": key,
                    "rememberPassword": false
                }));
                *added += 1;
            }
        };

        for line in text.lines() {
            let l = line.trim();
            if l.is_empty() || l.starts_with('#') {
                continue;
            }
            let mut parts = l.splitn(2, |c: char| c.is_whitespace() || c == '=');
            let k = parts.next().unwrap_or("").to_lowercase();
            let v = parts.next().unwrap_or("").trim().to_string();
            match k.as_str() {
                "host" => {
                    flush(&cur_alias, &cur_host, &cur_user, cur_port, &cur_key, &mut added);
                    cur_alias = v.split_whitespace().next().unwrap_or("").to_string();
                    cur_host.clear();
                    cur_user.clear();
                    cur_port = 22;
                    cur_key.clear();
                }
                "hostname" => cur_host = v,
                "user" => cur_user = v,
                "port" => cur_port = v.parse().unwrap_or(22),
                "identityfile" => cur_key = v,
                _ => {}
            }
        }
        flush(&cur_alias, &cur_host, &cur_user, cur_port, &cur_key, &mut added);
        json!({ "added": added, "profiles": self.get_profiles() })
    }

    pub fn generate_ssh_key(&self, name: &str, algorithm: &str) -> Result<Value, String> {
        let ssh_dir = dirs::home_dir()
            .ok_or("Dossier utilisateur introuvable")?
            .join(".ssh");
        fs::create_dir_all(&ssh_dir).map_err(|e| e.to_string())?;
        let is_rsa = algorithm.eq_ignore_ascii_case("rsa");
        let clean: String = name
            .chars()
            .filter(|c| c.is_alphanumeric() || *c == '_' || *c == '-' || *c == '.')
            .collect();
        let fname = if clean.is_empty() {
            if is_rsa { "id_rsa_macvise" } else { "id_ed25519_macvise" }.to_string()
        } else {
            clean
        };
        let key_path = ssh_dir.join(&fname);
        if key_path.exists() {
            return Err(format!("La clé {} existe déjà.", key_path.display()));
        }
        let mut cmd = Command::new("ssh-keygen");
        if is_rsa {
            cmd.args(["-t", "rsa", "-b", "4096"]);
        } else {
            cmd.args(["-t", "ed25519"]);
        }
        cmd.args(["-f", key_path.to_str().unwrap_or(""), "-N", "", "-C", "macvise-rust"]);
        let out = cmd.output().map_err(|e| format!("ssh-keygen introuvable : {}", e))?;
        if !out.status.success() {
            return Err(String::from_utf8_lossy(&out.stderr).to_string());
        }
        let pub_path = format!("{}.pub", key_path.display());
        let pub_key = fs::read_to_string(&pub_path).unwrap_or_default().trim().to_string();
        Ok(json!({
            "success": true,
            "privatePath": key_path.display().to_string(),
            "publicKey": pub_key,
            "message": format!("Clé {} générée avec succès !", if is_rsa { "RSA 4096" } else { "Ed25519" })
        }))
    }
}
