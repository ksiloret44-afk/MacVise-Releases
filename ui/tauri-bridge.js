'use strict';

// Pont Tauri 2 -> window.macvise (100% compatible avec l'UI MacVise existante)
(function () {
  const tauri = window.__TAURI__;
  if (!tauri || !tauri.core) {
    console.error('Tauri runtime indisponible.');
    return;
  }
  const invoke = (cmd, args) => tauri.core.invoke(cmd, args || {});

  window.macvise = {
    getAppVersion: () => invoke('app_version'),
    getSettings: () => invoke('settings_get'),
    saveSettings: (partial) => invoke('settings_save', { partial }),
    getProfiles: () => invoke('profiles_list'),
    saveProfile: (profile) => invoke('profiles_save', { profile }),
    deleteProfile: (id) => invoke('profiles_delete', { id }),
    updateProfileBookmarks: (id, bookmarks) => invoke('profiles_update_bookmarks', { id, bookmarks }),
    exportVault: (passphrase) => invoke('vault_export', { passphrase }),
    importVault: (passphrase) => invoke('vault_import', { passphrase }),
    importSSHConfig: () => invoke('profiles_import_ssh_config'),
    importFileZilla: async () => ({ canceled: true, added: 0 }),
    generateSSHKey: (name, algorithm) => invoke('keys_generate', { name, algorithm }),
    installPublicKey: (publicKey) => invoke('keys_install', { publicKey }),
    pickKeyFile: () => invoke('dialog_pick_key'),
    checkUpdate: () => invoke('app_check_update'),
    installUpdate: async () => false,
    openExternal: (url) => invoke('app_open_external', { url }),

    getHomeDir: () => invoke('local_home'),
    listLocal: (dirPath) => invoke('local_list', { dirPath: dirPath || null }),
    mkdirLocal: (dirPath) => invoke('local_mkdir', { dirPath }),
    compressLocal: (dir, names, archiveName) => invoke('local_compress', { dir, names, archiveName }),
    extractLocal: (dir, fileName) => invoke('local_extract', { dir, fileName }),

    connect: (profile) => invoke('ssh_connect', { profile }),
    disconnect: () => invoke('ssh_disconnect'),
    listRemote: async (remotePath) => {
      const res = await invoke('sftp_list', { remotePath });
      return Array.isArray(res) ? res : (res && Array.isArray(res.items) ? res.items : []);
    },
    uploadPath: (localPath, remoteDir) => invoke('sftp_upload', { localPath, remoteDir }),
    downloadPath: (remotePath, isDir, localDir) => invoke('sftp_download', { remotePath, isDir, localDir }),
    mkdirRemote: (remotePath) => invoke('sftp_mkdir', { remotePath }),
    renameRemote: (oldPath, newPath) => invoke('sftp_rename', { oldPath, newPath }),
    deleteRemote: (remotePath, isDir) => invoke('sftp_delete', { remotePath, isDir }),
    previewRemote: (remotePath) => invoke('sftp_preview', { remotePath }),
    editRemote: (remotePath) => invoke('sftp_edit', { remotePath }),
    readRemoteText: (remotePath) => invoke('sftp_read_text', { remotePath }),
    writeRemoteText: (remotePath, content) => invoke('sftp_write_text', { remotePath, content }),
    compressRemote: async () => { throw new Error('Compression distante bientôt disponible dans la Beta Rust.'); },
    extractRemote: async () => { throw new Error('Extraction distante bientôt disponible dans la Beta Rust.'); },
    fetchTelemetry: () => invoke('ssh_telemetry'),
    syncFolders: async () => { throw new Error('Sync miroir bientôt disponible dans la Beta Rust.'); },
    execQuick: (cwd, command) => invoke('ssh_exec_quick', { cwd, command }),

    openShell: (cols, rows) => invoke('term_open', { cols, rows }),
    writeShell: (data) => { invoke('term_write', { data }).catch(() => {}); },
    resizeShell: (cols, rows) => { invoke('term_resize', { cols, rows }).catch(() => {}); },

    startTunnel: (cfg) => invoke('tunnel_start', { cfg }),
    stopTunnel: (id) => invoke('tunnel_stop', { id }),
    listTunnels: () => invoke('tunnel_list'),

    sendChat: async () => { throw new Error('Le chat serveur n’est pas encore disponible dans la Bêta Rust.'); },
    createRoom: async () => { throw new Error('Le chat serveur n’est pas encore disponible dans la Bêta Rust.'); },
    setChatEnabled: async () => false,

    on: (channel, handler) => {
      let unlisten = null;
      tauri.event.listen(channel, (ev) => handler(ev.payload)).then((fn) => { unlisten = fn; });
      return () => { if (unlisten) unlisten(); };
    }
  };
})();
