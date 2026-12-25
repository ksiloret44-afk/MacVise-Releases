'use strict';

(async function initMacVise() {
  const api = window.macvise;
  const $ = (id) => document.getElementById(id);

  const THEMES = [
    { id: 'obsidian', name: 'Obsidian', bg: '#12141a', fg: '#e6edf5', accent: '#47c78f', cursor: '#59d98c', secret: false },
    { id: 'matrix', name: 'Matrix', bg: '#050d05', fg: '#33f259', accent: '#24e652', cursor: '#1aff4d', secret: false },
    { id: 'macviseClassic', name: 'MacVise Classic', bg: '#0c0d10', fg: '#d9d9d9', accent: '#4094f2', cursor: '#f2f2f2', secret: false },
    { id: 'solarizedDark', name: 'Solarized Dark', bg: '#002b36', fg: '#839496', accent: '#2aa198', cursor: '#2aa198', secret: false },
    { id: 'cyberpunkNeon', name: 'Cyberpunk Neon', bg: '#140524', fg: '#ff40d9', accent: '#ff38d1', cursor: '#00f2ff', secret: true },
    { id: 'retroCRT', name: 'Retro CRT 1984', bg: '#0f0a00', fg: '#ffb800', accent: '#ffb30d', cursor: '#ffd94d', secret: true }
  ];

  const TAG_COLORS = {
    cyan: '#38bdf8',
    green: '#22c55e',
    pink: '#ff38d1',
    orange: '#fb923c',
    purple: '#a855f7',
    red: '#ef4444'
  };

  let settings = await api.getSettings();
  let profiles = await api.getProfiles();
  let editingProfileId = null;
  let selectedProfileId = null;
  let selectedColorTag = 'cyan';

  // Remplacement de window.prompt() (non supporté par Electron)
  function showPromptModal(title, defaultValue = '') {
    return new Promise((resolve) => {
      const overlay = document.createElement('div');
      overlay.className = 'modal-overlay';
      overlay.style.zIndex = '9999';
      overlay.innerHTML = `
        <div class="modal-card" style="max-width:420px;width:90%">
          <h3 style="margin:0 0 12px">${escapeHtml(title)}</h3>
          <input type="text" class="prompt-input" style="width:100%;box-sizing:border-box;margin-bottom:14px" />
          <div style="display:flex;justify-content:flex-end;gap:8px">
            <button type="button" class="btn-secondary prompt-cancel">Annuler</button>
            <button type="button" class="btn-primary prompt-ok">Valider</button>
          </div>
        </div>`;
      const input = overlay.querySelector('.prompt-input');
      input.value = defaultValue;
      const done = (val) => { overlay.remove(); resolve(val); };
      overlay.querySelector('.prompt-cancel').addEventListener('click', () => done(null));
      overlay.querySelector('.prompt-ok').addEventListener('click', () => done(input.value));
      input.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') done(input.value);
        else if (e.key === 'Escape') done(null);
      });
      document.body.appendChild(overlay);
      input.focus();
      input.select();
    });
  }

  const homeDir = await api.getHomeDir();
  let localPath = homeDir;
  let localParent = homeDir;
  let localItems = [];
  let selectedLocal = null;
  let showLocalHidden = false;

  let remoteHome = '/';
  let remotePath = '/';
  let remoteItems = [];
  let selectedRemote = null;
  let showRemoteHidden = false;

  let activeTab = 'sftp';
  let term = null;
  let fitAddon = null;
  let termReady = false;

  let chatRooms = [];
  let chatPeers = [];
  let chatMessages = [];
  let activeRoomId = 'general';
  let unreadTotal = 0;

  let wizStep = 0;
  let versionClicks = 0;

  const ver = await api.getAppVersion();
  $('versionBadge').textContent = `v${ver} · Rust Beta`;
  updateSettingsVersionLabel();

  function updateSettingsVersionLabel() {
    $('settingsVersionEaster').textContent = settings.secretThemesUnlocked
      ? `MacVise v${ver} · 🔓 Thèmes secrets débloqués`
      : `MacVise v${ver}`;
  }

  function currentThemeObj() {
    return THEMES.find(t => t.id === settings.theme) || THEMES[0];
  }

  function applyThemeAndAppearance() {
    const t = currentThemeObj();
    document.documentElement.setAttribute('data-theme', t.id);
    document.documentElement.setAttribute('data-appearance', settings.appearance || 'dark');
    if (term) {
      term.options.theme = { background: t.bg, foreground: t.fg, cursor: t.cursor };
    }
    renderThemeCards($('wizThemeCards'));
    renderThemeCards($('settingsThemeCards'));
  }

  function renderThemeCards(container) {
    if (!container) return;
    container.innerHTML = '';
    const available = THEMES.filter(t => !t.secret || settings.secretThemesUnlocked);
    for (const t of available) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'tcard' + (settings.theme === t.id ? ' active' : '');
      btn.style.background = t.bg;
      btn.style.color = t.fg;
      btn.innerHTML = `
        <span class="tswatch" style="background:${t.accent}"></span>
        <span style="font-weight:700;font-size:12.5px">${t.name}${t.secret ? ' ✨' : ''}</span>
      `;
      btn.addEventListener('click', async () => {
        settings = await api.saveSettings({ theme: t.id });
        applyThemeAndAppearance();
      });
      container.appendChild(btn);
    }
  }

  applyThemeAndAppearance();
  $('chatNickInput').value = settings.chatNickname || '';

  function applyLanguage() {
    const dict = (window.MACVISE_I18N && window.MACVISE_I18N[settings.language]) || window.MACVISE_I18N.fr;
    $('profileSearch').placeholder = dict.searchPlaceholder;
    $('btnOpenWizard').textContent = dict.wizard;
    $('btnOpenSettingsLogin').textContent = dict.settings;
    $('btnCheckUpdateLogin').textContent = dict.updates;
    $('btnConnect').textContent = dict.connect;
    $('btnSaveProfile').textContent = dict.save;
    $('btnDisconnect').textContent = dict.disconnect;
    $('btnOpenSync').textContent = dict.syncBtn;
    $('btnUpload').textContent = dict.upload;
    $('btnDownload').textContent = dict.download;
    $('btnRemotePreview').textContent = dict.preview;
    $('btnRemoteEdit').textContent = dict.edit;
    $('btnRemoteMkdir').textContent = dict.newFolder;
    $('btnRemoteRename').textContent = dict.rename;
    $('btnRemoteDelete').textContent = dict.del;
    const tSftp = document.querySelector('.tab-btn[data-tab="sftp"]');
    const tTerm = document.querySelector('.tab-btn[data-tab="terminal"]');
    const tTun = document.querySelector('.tab-btn[data-tab="tunnels"]');
    if (tSftp) tSftp.textContent = dict.tabSftp;
    if (tTerm) tTerm.textContent = dict.tabTerm;
    if (tTun) tTun.textContent = dict.tabTunnels;
  }
  applyLanguage();

  // MARK: - Assistant de premier lancement (3 étapes)
  function openWizard() {
    wizStep = 0;
    $('wizAppearance').value = settings.appearance || 'dark';
    $('wizNick').value = settings.chatNickname || '';
    $('wizSrvFeedback').textContent = '';
    syncWizardUI();
    $('onboardingModal').classList.remove('hidden');
  }

  function syncWizardUI() {
    [0, 1, 2].forEach(i => {
      $(`wizStep${i}`).classList.toggle('hidden', i !== wizStep);
      const pill = document.querySelector(`.wstep[data-step="${i}"]`);
      if (pill) pill.classList.toggle('active', i === wizStep);
    });
    $('btnWizBack').classList.toggle('hidden', wizStep === 0);
    $('btnWizNext').textContent = wizStep === 2 ? 'Terminer ✓' : 'Suivant →';
  }

  if (!settings.hasCompletedOnboarding) openWizard();

  $('btnOpenWizard').addEventListener('click', openWizard);
  document.querySelectorAll('#wizLangGrid .choice-card').forEach(btn => {
    btn.addEventListener('click', async () => {
      document.querySelectorAll('#wizLangGrid .choice-card').forEach(b => b.classList.remove('active'));
      btn.classList.add('active');
      settings = await api.saveSettings({ language: btn.dataset.lang });
    });
  });

  $('wizAppearance').addEventListener('change', async (e) => {
    settings = await api.saveSettings({ appearance: e.target.value });
    applyThemeAndAppearance();
  });

  $('btnWizAddServer').addEventListener('click', async () => {
    const host = $('wizSrvHost').value.trim();
    const user = $('wizSrvUser').value.trim() || 'root';
    if (!host) { $('wizSrvFeedback').textContent = 'Saisissez une adresse IP ou un hôte.'; return; }
    try {
      profiles = await api.saveProfile({
        name: $('wizSrvName').value.trim() || `${user}@${host}`,
        host,
        port: Number($('wizSrvPort').value) || 22,
        username: user,
        authMethod: 'password',
        password: $('wizSrvPwd').value,
        rememberPassword: Boolean($('wizSrvPwd').value),
        colorTag: 'cyan'
      });
      renderProfiles();
      $('wizSrvName').value = '';
      $('wizSrvHost').value = '';
      $('wizSrvPwd').value = '';
      $('wizSrvFeedback').textContent = `✅ Serveur ajouté (${profiles.length} enregistré(s)).`;
    } catch (err) {
      $('wizSrvFeedback').textContent = `⚠️ ${err.message || err}`;
    }
  });

  $('btnWizBack').addEventListener('click', () => { if (wizStep > 0) { wizStep--; syncWizardUI(); } });
  $('btnWizSkip').addEventListener('click', async () => {
    settings = await api.saveSettings({ hasCompletedOnboarding: true });
    $('onboardingModal').classList.add('hidden');
  });
  $('btnWizNext').addEventListener('click', async () => {
    if (wizStep < 2) {
      wizStep++;
      syncWizardUI();
      return;
    }
    const nick = $('wizNick').value.trim() || settings.chatNickname;
    settings = await api.saveSettings({ chatNickname: nick, hasCompletedOnboarding: true });
    $('chatNickInput').value = settings.chatNickname;
    $('onboardingModal').classList.add('hidden');
  });

  // MARK: - Fenêtre Réglages (+ Easter Egg 5 clics sur la version)
  function openSettings() {
    $('setLang').value = settings.language || 'fr';
    $('setAppearance').value = settings.appearance || 'dark';
    $('setNick').value = settings.chatNickname || '';
    $('setConcurrency').value = String(settings.concurrency || 2);
    $('setConflict').value = settings.conflictPolicy || 'overwrite';
    $('setAutoUpdate').checked = settings.autoUpdateEnabled !== false;
    renderThemeCards($('settingsThemeCards'));
    updateSettingsVersionLabel();
    $('settingsModal').classList.remove('hidden');
  }

  $('btnOpenSettingsLogin').addEventListener('click', openSettings);
  $('btnOpenSettingsWs').addEventListener('click', openSettings);
  $('btnCloseSettings').addEventListener('click', () => $('settingsModal').classList.add('hidden'));
  $('btnSettingsDone').addEventListener('click', () => $('settingsModal').classList.add('hidden'));

  $('setLang').addEventListener('change', async (e) => {
    settings = await api.saveSettings({ language: e.target.value });
    applyLanguage();
  });
  $('setConcurrency').addEventListener('change', async (e) => { settings = await api.saveSettings({ concurrency: Number(e.target.value) }); });
  $('setConflict').addEventListener('change', async (e) => { settings = await api.saveSettings({ conflictPolicy: e.target.value }); });
  $('setAutoUpdate').addEventListener('change', async (e) => { settings = await api.saveSettings({ autoUpdateEnabled: e.target.checked }); });
  $('setAppearance').addEventListener('change', async (e) => {
    settings = await api.saveSettings({ appearance: e.target.value });
    applyThemeAndAppearance();
  });
  $('setNick').addEventListener('change', async (e) => {
    settings = await api.saveSettings({ chatNickname: e.target.value.trim() || 'Utilisateur' });
    $('chatNickInput').value = settings.chatNickname;
    renderChatMessages();
  });

  $('settingsVersionEaster').addEventListener('click', async () => {
    versionClicks++;
    if (versionClicks >= 5 && !settings.secretThemesUnlocked) {
      settings = await api.saveSettings({ secretThemesUnlocked: true });
      updateSettingsVersionLabel();
      applyThemeAndAppearance();
      alert('🔓 Thèmes secrets débloqués : Cyberpunk Neon & Retro CRT 1984 !');
    }
  });

  let pendingUpdate = null;

  async function runUpdateCheck(silent = false) {
    const res = await api.checkUpdate();
    if (res.available && res.url) {
      pendingUpdate = res;
      $('updTitle').textContent = `Nouvelle version v${res.latest} disponible`;
      $('updNotes').textContent = res.notes || `Mise à jour MacVise v${res.latest} disponible.`;
      $('updProgressWrap').classList.add('hidden');
      $('btnUpdInstall').disabled = false;
      $('updateModal').classList.remove('hidden');
    } else if (!silent) {
      alert(`MacVise v${res.current} est à jour.`);
    }
  }
  $('btnCheckUpdateLogin').addEventListener('click', () => runUpdateCheck(false));
  $('btnSettingsUpdate').addEventListener('click', () => runUpdateCheck(false));
  $('btnCloseUpdate').addEventListener('click', () => $('updateModal').classList.add('hidden'));
  $('btnUpdLater').addEventListener('click', () => $('updateModal').classList.add('hidden'));
  $('btnUpdInstall').addEventListener('click', async () => {
    if (!pendingUpdate) return;
    $('btnUpdInstall').disabled = true;
    $('updProgressWrap').classList.remove('hidden');
    try {
      await api.installUpdate(pendingUpdate);
    } catch (err) {
      alert(err.message || String(err));
      $('btnUpdInstall').disabled = false;
    }
  });
  api.on('update:progress', ({ pct }) => {
    $('updProgressText').textContent = `Téléchargement sécurisé & vérification SHA-256… (${pct}%)`;
    $('updProgressFill').style.width = `${pct}%`;
  });
  if (settings.autoUpdateEnabled !== false) {
    setTimeout(() => runUpdateCheck(true), 2500);
  }

  // MARK: - Profils SSH
  document.querySelectorAll('#colorDots .cdot').forEach(btn => {
    btn.addEventListener('click', () => {
      selectedColorTag = btn.dataset.color;
      document.querySelectorAll('#colorDots .cdot').forEach(b => b.classList.toggle('active', b === btn));
    });
  });

  function setColorDot(color) {
    selectedColorTag = TAG_COLORS[color] ? color : 'cyan';
    document.querySelectorAll('#colorDots .cdot').forEach(b => b.classList.toggle('active', b.dataset.color === selectedColorTag));
  }

  function renderProfiles() {
    const q = ($('profileSearch').value || '').trim().toLowerCase();
    const box = $('profilesList');
    box.innerHTML = '';
    const filtered = profiles.filter(p => !q || p.name.toLowerCase().includes(q) || p.host.toLowerCase().includes(q) || p.username.toLowerCase().includes(q));
    if (!filtered.length) {
      box.innerHTML = '<div class="muted" style="padding:8px">Aucun serveur enregistré.</div>';
      return;
    }
    for (const p of filtered) {
      const el = document.createElement('div');
      el.className = 'profile-item' + (p.id === editingProfileId ? ' active' : '');
      const dotColor = TAG_COLORS[p.colorTag] || TAG_COLORS.cyan;
      el.innerHTML = `
        <span class="p-dot" style="background:${dotColor}"></span>
        <div class="p-info">
          <div class="p-name">${escapeHtml(p.name)}</div>
          <div class="profile-meta">${escapeHtml(p.username)}@${escapeHtml(p.host)}:${p.port}</div>
        </div>
        <button class="profile-del" title="Supprimer">✕</button>
      `;
      el.addEventListener('click', (ev) => {
        if (ev.target.classList.contains('profile-del')) return;
        loadProfileIntoForm(p);
      });
      el.addEventListener('dblclick', () => {
        loadProfileIntoForm(p);
        doConnect();
      });
      el.querySelector('.profile-del').addEventListener('click', async () => {
        profiles = await api.deleteProfile(p.id);
        if (editingProfileId === p.id) clearForm();
        renderProfiles();
      });
      box.appendChild(el);
    }
  }
  $('profileSearch').addEventListener('input', () => {
    const val = ($('profileSearch').value || '').trim().toLowerCase();
    if (val === 'snake' && window.launchSnakeSSH) {
      $('profileSearch').value = '';
      window.launchSnakeSSH();
    } else if (val === 'matrix' && window.launchMatrixRain) {
      $('profileSearch').value = '';
      window.launchMatrixRain();
    } else if ((val === 'maman' || val === 'jordan') && window.launchMomJordan) {
      $('profileSearch').value = '';
      window.launchMomJordan();
    } else if (val === 'mars' && window.launchMarsRover) {
      $('profileSearch').value = '';
      window.launchMarsRover();
    } else if (val === 'hacker' && window.launchHackerHollywood) {
      $('profileSearch').value = '';
      window.launchHackerHollywood('MAINFRAME');
    }
    renderProfiles();
  });

  function loadProfileIntoForm(p) {
    editingProfileId = p.id;
    $('formTitle').textContent = p.name;
    $('fName').value = p.name;
    $('fProtocol').value = p.protocol || 'sftp';
    $('ftpWarnBanner').classList.toggle('hidden', $('fProtocol').value !== 'ftp');
    $('fHost').value = p.host;
    $('fPort').value = p.port;
    $('fUser').value = p.username;
    $('fAuth').value = p.authMethod || 'password';
    $('fKeyPath').value = p.keyPath || '';
    $('fJumpHost').value = p.jumpHost || '';
    $('fOtp').value = '';
    $('fPassword').value = '';
    $('fPassword').placeholder = p.hasSavedPassword ? '•••••••• (enregistré)' : '••••••••';
    $('fRemember').checked = Boolean(p.rememberPassword);
    setColorDot(p.colorTag || 'cyan');
    syncAuthFields();
    renderProfiles();
  }

  function clearForm() {
    editingProfileId = null;
    $('formTitle').textContent = 'Connexion SSH / SFTP';
    $('fName').value = '';
    $('fProtocol').value = 'sftp';
    $('ftpWarnBanner').classList.add('hidden');
    $('fHost').value = '';
    $('fPort').value = '22';
    $('fUser').value = 'root';
    $('fAuth').value = 'password';
    $('fKeyPath').value = '';
    $('fJumpHost').value = '';
    $('fOtp').value = '';
    $('fPassword').value = '';
    $('fPassword').placeholder = '••••••••';
    $('fRemember').checked = true;
    setColorDot('cyan');
    syncAuthFields();
    renderProfiles();
  }

  function syncAuthFields() {
    const isKey = $('fAuth').value === 'key';
    $('keyPathWrap').classList.toggle('hidden', !isKey);
    $('pwdLabel').textContent = isKey ? 'Passphrase de la clé (optionnel)' : 'Mot de passe';
  }
  $('fAuth').addEventListener('change', syncAuthFields);
  $('fProtocol').addEventListener('change', () => {
    const proto = $('fProtocol').value;
    $('ftpWarnBanner').classList.toggle('hidden', proto !== 'ftp');
    if (proto === 'sftp' && $('fPort').value === '21') $('fPort').value = '22';
    else if ((proto === 'ftp' || proto === 'ftps') && $('fPort').value === '22') $('fPort').value = '21';
  });
  $('btnNewProfile').addEventListener('click', clearForm);
  $('btnPickKey').addEventListener('click', async () => {
    const chosen = await api.pickKeyFile();
    if (chosen) $('fKeyPath').value = chosen;
  });

  function collectFormProfile() {
    return {
      id: editingProfileId,
      name: $('fName').value.trim(),
      protocol: $('fProtocol').value,
      host: $('fHost').value.trim(),
      port: Number($('fPort').value) || 22,
      username: $('fUser').value.trim(),
      authMethod: $('fAuth').value,
      keyPath: $('fKeyPath').value.trim(),
      jumpHost: $('fJumpHost').value.trim(),
      otpCode: $('fOtp').value.trim(),
      password: $('fPassword').value,
      rememberPassword: $('fRemember').checked,
      colorTag: selectedColorTag
    };
  }

  $('btnSaveProfile').addEventListener('click', async () => {
    const p = collectFormProfile();
    if (!p.host || !p.username) return showLoginError('Veuillez saisir un hôte et un utilisateur.');
    try {
      profiles = await api.saveProfile(p);
      const saved = profiles.find(x => x.host === p.host && x.username === p.username && x.port === p.port);
      if (saved) editingProfileId = saved.id;
      hideLoginError();
      renderProfiles();
    } catch (err) {
      showLoginError(err.message || String(err));
    }
  });

  function showLoginError(msg) { $('loginError').textContent = msg; $('loginError').classList.remove('hidden'); }
  function hideLoginError() { $('loginError').classList.add('hidden'); }

  async function doConnect() {
    const p = collectFormProfile();
    const hLower = (p.host || '').trim().toLowerCase();
    if (['hacktheplanet', '42', 'mainframe', 'gibson', 'matrix'].includes(hLower) && window.launchHackerHollywood) {
      return window.launchHackerHollywood(p.host);
    }
    if (['mars', 'nasa', 'apollo', 'space'].includes(hLower) && window.launchMarsRover) {
      return window.launchMarsRover();
    }
    if (['maman', 'jordan'].includes(hLower) && window.launchMomJordan) {
      return window.launchMomJordan();
    }
    if (!p.host || !p.username) return showLoginError('Veuillez saisir un hôte et un utilisateur.');
    hideLoginError();
    $('btnConnect').disabled = true;
    $('btnConnect').textContent = 'Connexion…';
    try {
      if (p.rememberPassword) {
        profiles = await api.saveProfile(p);
        const saved = profiles.find(x => x.host === p.host && x.username === p.username && x.port === p.port);
        if (saved) { editingProfileId = saved.id; p.id = saved.id; }
        renderProfiles();
      }
      const res = await api.connect(p);
      selectedProfileId = (res.profile && res.profile.id) || editingProfileId || null;
      remoteHome = res.homePath || '/';
      remotePath = remoteHome;
      $('connectedLabel').textContent = `${res.profile.name} — ${res.profile.username}@${res.profile.host}`;
      $('loginView').classList.add('hidden');
      $('workspaceView').classList.remove('hidden');
      switchTab('sftp');
      renderSnippets();
      await Promise.all([refreshLocal(), refreshRemote()]);
    } catch (err) {
      showLoginError(err.message || String(err));
    } finally {
      $('btnConnect').disabled = false;
      $('btnConnect').textContent = 'Se connecter';
    }
  }

  $('btnConnect').addEventListener('click', doConnect);
  $('btnDisconnect').addEventListener('click', async () => {
    await api.disconnect();
    onDisconnected();
  });

  function onDisconnected() {
    if (term) { term.dispose(); term = null; termReady = false; }
    $('workspaceView').classList.add('hidden');
    $('loginView').classList.remove('hidden');
  }

  // MARK: - Onglets
  function switchTab(tab) {
    activeTab = tab;
    document.querySelectorAll('.tab-btn').forEach(b => b.classList.toggle('active', b.dataset.tab === tab));
    document.querySelectorAll('.tab-pane').forEach(p => p.classList.toggle('active', p.id === `tab-${tab}`));
    if (tab === 'terminal') ensureTerminal();
    if (tab === 'chat') { unreadTotal = 0; updateUnreadBadge(); scrollChatBottom(); }
  }
  document.querySelectorAll('.tab-btn').forEach(b => b.addEventListener('click', () => switchTab(b.dataset.tab)));

  // MARK: - SFTP
  function formatSize(bytes) {
    if (!bytes) return '0 o';
    const units = ['o', 'Ko', 'Mo', 'Go'];
    let i = 0; let val = bytes;
    while (val >= 1024 && i < units.length - 1) { val /= 1024; i++; }
    return `${val.toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
  }

  function formatDate(ms) {
    if (!ms) return '';
    const d = new Date(ms);
    return `${String(d.getDate()).padStart(2, '0')}/${String(d.getMonth() + 1).padStart(2, '0')}/${d.getFullYear()} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  }

  let selectedLocalItems = [];
  let selectedRemoteItems = [];

  async function loadRemoteDir(p) {
    remotePath = p || '/';
    await refreshRemote();
  }

  function isArchiveName(name) {
    const l = String(name || '').toLowerCase();
    return l.endsWith('.zip') || l.endsWith('.tar.gz') || l.endsWith('.tgz') || l.endsWith('.tar') || l.endsWith('.tar.bz2') || l.endsWith('.tar.xz');
  }

  let activeCtxMenu = null;
  function closeCtxMenu() {
    if (activeCtxMenu) { activeCtxMenu.remove(); activeCtxMenu = null; }
  }
  document.addEventListener('click', closeCtxMenu);

  function showFileCtxMenu(x, y, isRemote) {
    closeCtxMenu();
    const sel = isRemote ? selectedRemoteItems : selectedLocalItems;
    if (!sel.length) return;
    const menu = document.createElement('div');
    menu.className = 'ctx-menu';
    menu.style.left = Math.min(x, window.innerWidth - 230) + 'px';
    menu.style.top = Math.min(y, window.innerHeight - 120) + 'px';

    const btnZip = document.createElement('button');
    btnZip.className = 'ctx-item';
    btnZip.textContent = sel.length === 1 ? '📦 Compresser en .zip…' : `📦 Compresser ${sel.length} éléments en .zip…`;
    btnZip.addEventListener('click', async () => {
      closeCtxMenu();
      const defName = sel.length === 1 ? `${sel[0].name}.zip` : 'archive.zip';
      const archiveName = await showPromptModal("Nom de l'archive ZIP :", defName);
      if (!archiveName || !archiveName.trim()) return;
      try {
        if (isRemote) {
          await api.compressRemote(remotePath, sel, archiveName.trim());
          await refreshRemote();
        } else {
          await api.compressLocal(localPath, sel.map(i => i.name), archiveName.trim());
          await refreshLocal();
        }
      } catch (err) { alert(err.message || String(err)); }
    });
    menu.appendChild(btnZip);

    if (sel.length === 1 && !sel[0].isDir && isArchiveName(sel[0].name)) {
      const btnUnzip = document.createElement('button');
      btnUnzip.className = 'ctx-item';
      btnUnzip.textContent = '📂 Décompresser ici';
      btnUnzip.addEventListener('click', async () => {
        closeCtxMenu();
        try {
          if (isRemote) {
            await api.extractRemote(remotePath, sel[0]);
            await refreshRemote();
          } else {
            await api.extractLocal(localPath, sel[0].name);
            await refreshLocal();
          }
        } catch (err) { alert(err.message || String(err)); }
      });
      menu.appendChild(btnUnzip);
    }

    document.body.appendChild(menu);
    activeCtxMenu = menu;
  }

  async function refreshLocal() {
    try {
      const res = await api.listLocal(localPath);
      localPath = res.currentPath;
      localParent = res.parentPath;
      localItems = showLocalHidden ? res.items : res.items.filter(x => !x.name.startsWith('.'));
      selectedLocal = null;
      selectedLocalItems = [];
      $('localPathInput').value = localPath;
      renderFileList($('localFileList'), localItems, false, async (item) => {
        if (item.isDir) { localPath = item.path; await refreshLocal(); }
      });
    } catch {}
  }

  async function refreshRemote() {
    try {
      const all = await api.listRemote(remotePath);
      remoteItems = showRemoteHidden ? all : all.filter(x => !x.name.startsWith('.'));
      selectedRemote = null;
      selectedRemoteItems = [];
      $('remotePathInput').value = remotePath;
      renderFileList($('remoteFileList'), remoteItems, true, async (item) => {
        if (item.isDir) { remotePath = item.path; await refreshRemote(); }
        else { await openRemotePreview(item); }
      });
    } catch {}
  }

  function renderFileList(container, items, isRemote, onDblClick) {
    container.innerHTML = '';
    for (const item of items) {
      const row = document.createElement('div');
      row.className = 'file-row';
      row.innerHTML = `
        <span>${item.isDir ? '📁' : '📄'}</span>
        <span class="file-name">${escapeHtml(item.name)}</span>
        <span class="file-size">${item.isDir ? '—' : formatSize(item.size)}</span>
        <span class="file-date">${formatDate(item.mtime)}</span>
      `;
      row.addEventListener('click', (e) => {
        const list = isRemote ? selectedRemoteItems : selectedLocalItems;
        if (e.ctrlKey || e.metaKey) {
          const idx = list.findIndex(x => x.path === item.path);
          if (idx >= 0) { list.splice(idx, 1); row.classList.remove('selected'); }
          else { list.push(item); row.classList.add('selected'); }
        } else {
          container.querySelectorAll('.file-row').forEach(r => r.classList.remove('selected'));
          row.classList.add('selected');
          list.length = 0;
          list.push(item);
        }
        if (isRemote) selectedRemote = list[list.length - 1] || null;
        else selectedLocal = list[list.length - 1] || null;
      });
      row.addEventListener('contextmenu', (e) => {
        e.preventDefault();
        const list = isRemote ? selectedRemoteItems : selectedLocalItems;
        if (!list.some(x => x.path === item.path)) {
          container.querySelectorAll('.file-row').forEach(r => r.classList.remove('selected'));
          row.classList.add('selected');
          list.length = 0;
          list.push(item);
          if (isRemote) selectedRemote = item;
          else selectedLocal = item;
        }
        showFileCtxMenu(e.clientX, e.clientY, isRemote);
      });
      row.addEventListener('dblclick', () => onDblClick(item));
      container.appendChild(row);
    }
  }

  $('btnLocalUp').addEventListener('click', () => { localPath = localParent; refreshLocal(); });
  $('btnLocalHome').addEventListener('click', () => { localPath = homeDir; refreshLocal(); });
  $('btnLocalRefresh').addEventListener('click', refreshLocal);
  $('btnLocalHidden').addEventListener('click', () => {
    showLocalHidden = !showLocalHidden;
    $('btnLocalHidden').classList.toggle('active-toggle', showLocalHidden);
    refreshLocal();
  });
  $('localPathInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') { localPath = e.target.value.trim(); refreshLocal(); } });

  $('btnRemoteUp').addEventListener('click', () => {
    const parts = remotePath.replace(/\/+$/, '').split('/').filter(Boolean);
    parts.pop();
    remotePath = '/' + parts.join('/');
    refreshRemote();
  });
  $('btnRemoteHome').addEventListener('click', () => { remotePath = remoteHome; refreshRemote(); });
  $('btnRemoteRefresh').addEventListener('click', refreshRemote);
  $('btnRemoteHidden').addEventListener('click', () => {
    showRemoteHidden = !showRemoteHidden;
    $('btnRemoteHidden').classList.toggle('active-toggle', showRemoteHidden);
    refreshRemote();
  });
  $('remotePathInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') { remotePath = e.target.value.trim() || '/'; refreshRemote(); } });

  async function openRemotePreview(item) {
    if (!item || item.isDir) return;
    try {
      const { text, truncated } = await api.previewRemote(item.path);
      $('previewTitle').textContent = `📄 ${item.name}${truncated ? ' (aperçu 128 Ko)' : ''}`;
      $('previewContent').textContent = text;
      $('previewModal').classList.remove('hidden');
    } catch (err) {
      alert(err.message || String(err));
    }
  }
  $('btnRemotePreview').addEventListener('click', () => {
    if (!selectedRemote || selectedRemote.isDir) return alert('Sélectionnez un fichier distant pour afficher son aperçu.');
    openRemotePreview(selectedRemote);
  });
  $('btnClosePreview').addEventListener('click', () => $('previewModal').classList.add('hidden'));

  $('btnUpload').addEventListener('click', async () => {
    if (!selectedLocal) return alert('Sélectionnez un fichier ou un dossier local à envoyer.');
    try {
      await api.uploadPath(selectedLocal.path, remotePath);
      await refreshRemote();
    } catch (err) { alert(err.message || String(err)); }
  });

  $('btnDownload').addEventListener('click', async () => {
    if (!selectedRemote) return alert('Sélectionnez un fichier ou un dossier distant à télécharger.');
    try {
      await api.downloadPath(selectedRemote.path, selectedRemote.isDir, localPath);
      await refreshLocal();
    } catch (err) { alert(err.message || String(err)); }
  });

  // Glisser-déposer Windows -> Serveur distant (fichiers & dossiers)
  const remoteDropZone = $('remoteFileList');
  remoteDropZone.addEventListener('dragover', (e) => { e.preventDefault(); remoteDropZone.style.outline = '2px dashed var(--accent)'; });
  remoteDropZone.addEventListener('dragleave', () => { remoteDropZone.style.outline = 'none'; });
  remoteDropZone.addEventListener('drop', async (e) => {
    e.preventDefault();
    remoteDropZone.style.outline = 'none';
    const files = Array.from(e.dataTransfer.files || []);
    for (const f of files) {
      const fPath = (api.getFilePath ? api.getFilePath(f) : '') || f.path || '';
      if (fPath) {
        try { await api.uploadPath(fPath, remotePath); } catch (err) { alert(err.message || String(err)); }
      }
    }
    await refreshRemote();
  });

  // Édition de fichier distant avec auto-upload
  $('btnRemoteEdit').addEventListener('click', async () => {
    if (!selectedRemote || selectedRemote.isDir) return alert('Sélectionnez un fichier distant à éditer.');
    try {
      await api.editRemote(selectedRemote.path);
    } catch (err) { alert(err.message || String(err)); }
  });
  api.on('edit:saved', ({ name }) => {
    $('transferBar').classList.remove('hidden');
    $('transferText').textContent = `✅ Fichier « ${name} » sauvegardé et ré-uploadé automatiquement sur le serveur.`;
    $('transferFill').style.width = '100%';
    setTimeout(() => $('transferBar').classList.add('hidden'), 2600);
    refreshRemote();
  });

  // Synchronisation Miroir de Dossiers
  $('btnOpenSync').addEventListener('click', () => {
    $('syncLocalDir').value = localPath;
    $('syncRemoteDir').value = remotePath;
    $('syncLog').textContent = 'Cliquez sur « Simuler » pour visualiser les différences avant synchronisation.';
    $('syncModal').classList.remove('hidden');
  });
  $('btnCloseSync').addEventListener('click', () => $('syncModal').classList.add('hidden'));

  async function runSync(dryRun) {
    const localDirVal = $('syncLocalDir').value.trim();
    const remoteDirVal = $('syncRemoteDir').value.trim();
    const directionVal = $('syncDirection').value;
    const deleteExtraVal = $('syncDeleteExtra').checked;
    $('syncLog').textContent = dryRun ? 'Analyse des différences en cours…' : 'Vérification avant synchronisation…';
    try {
      // C2 : avant toute exécution avec suppression, imposer une simulation + confirmation explicite du nombre de suppressions
      if (!dryRun && deleteExtraVal) {
        const sim = await api.syncFolders({
          localDir: localDirVal,
          remoteDir: remoteDirVal,
          direction: directionVal,
          deleteExtra: true,
          dryRun: true
        });
        const delCount = (sim.actions || []).filter(a => a.op === 'delete').length;
        if (delCount > 0) {
          const ok = await confirm(`⚠️ ATTENTION : cette synchronisation va SUPPRIMER définitivement ${delCount} fichier(s) (${directionVal === 'upload' ? 'sur le serveur' : 'en local'}).\n\nConfirmer la suppression ?`);
          if (!ok) {
            $('syncLog').textContent = 'Synchronisation annulée par l’utilisateur.';
            return;
          }
        }
      }
      const res = await api.syncFolders({
        localDir: localDirVal,
        remoteDir: remoteDirVal,
        direction: directionVal,
        deleteExtra: deleteExtraVal,
        dryRun
      });
      if (!res.actions.length) {
        $('syncLog').textContent = '✅ Les deux dossiers sont déjà parfaitement synchronisés.';
      } else {
        const lines = res.actions.map(a => `[${a.op.toUpperCase()}] ${a.rel}`);
        $('syncLog').textContent = (dryRun ? `Simulation (${res.actions.length} opération(s)) :\n` : `✅ Synchronisation terminée (${res.completed} opération(s)) :\n`) + lines.join('\n');
      }
      if (!dryRun) await Promise.all([refreshLocal(), refreshRemote()]);
    } catch (err) {
      $('syncLog').textContent = `⚠️ Erreur : ${err.message || err}`;
    }
  }
  $('btnSyncDryRun').addEventListener('click', () => runSync(true));
  $('btnSyncExecute').addEventListener('click', () => runSync(false));

  $('btnRemoteMkdir').addEventListener('click', async () => {
    const name = await showPromptModal('Nom du nouveau dossier distant :');
    if (!name || !name.trim()) return;
    try {
      const dest = (remotePath === '/' ? '' : remotePath.replace(/\/+$/, '')) + '/' + name.trim();
      await api.mkdirRemote(dest);
      await refreshRemote();
    } catch (err) { alert(err.message || String(err)); }
  });

  $('btnRemoteRename').addEventListener('click', async () => {
    if (!selectedRemote) return alert('Sélectionnez un élément distant à renommer.');
    const newName = await showPromptModal('Nouveau nom :', selectedRemote.name);
    if (!newName || !newName.trim() || newName.trim() === selectedRemote.name) return;
    try {
      const dest = (remotePath === '/' ? '' : remotePath.replace(/\/+$/, '')) + '/' + newName.trim();
      await api.renameRemote(selectedRemote.path, dest);
      await refreshRemote();
    } catch (err) { alert(err.message || String(err)); }
  });

  $('btnRemoteDelete').addEventListener('click', async () => {
    if (!selectedRemote) return;
    if (!(await confirm(`Supprimer « ${selectedRemote.name} » sur le serveur ?`))) return;
    try {
      await api.deleteRemote(selectedRemote.path, selectedRemote.isDir);
      await refreshRemote();
    } catch (err) { alert(err.message || String(err)); }
  });

  // MARK: - Terminal xterm.js + Snippets
  async function ensureTerminal() {
    if (!term) {
      const t = currentThemeObj();
      term = new window.Terminal({
        cursorBlink: true,
        fontFamily: 'Consolas, "Cascadia Code", monospace',
        fontSize: 13.5,
        theme: { background: t.bg, foreground: t.fg, cursor: t.cursor }
      });
      fitAddon = new window.FitAddon.FitAddon();
      term.loadAddon(fitAddon);
      term.open($('terminalContainer'));
      term.onData(data => api.writeShell(data));
      window.addEventListener('resize', () => {
        if (activeTab === 'terminal' && fitAddon && term) {
          fitAddon.fit();
          api.resizeShell(term.cols, term.rows);
        }
      });
    }
    setTimeout(async () => {
      fitAddon.fit();
      if (!termReady) {
        termReady = true;
        await api.openShell(term.cols, term.rows);
      } else {
        api.resizeShell(term.cols, term.rows);
      }
      term.focus();
    }, 60);
  }

  function renderSnippets() {
    const box = $('snippetsList');
    box.innerHTML = '';
    for (const s of (settings.snippets || [])) {
      const btn = document.createElement('button');
      btn.className = 'snippet-btn';
      btn.innerHTML = `<div class="snippet-title">${escapeHtml(s.name)}</div><div class="snippet-cmd">${escapeHtml(s.command)}</div>`;
      btn.addEventListener('click', () => {
        if (termReady) {
          api.writeShell(s.command + '\n');
          term.focus();
        }
      });
      box.appendChild(btn);
    }
  }

  $('btnAddSnippet').addEventListener('click', async () => {
    const name = await showPromptModal('Nom du raccourci :');
    if (!name || !name.trim()) return;
    const command = await showPromptModal('Commande SSH à exécuter :');
    if (!command || !command.trim()) return;
    const updated = [...(settings.snippets || []), { name: name.trim(), command: command.trim() }];
    settings = await api.saveSettings({ snippets: updated });
    renderSnippets();
  });

  // MARK: - Tunnels
  function renderTunnels(list) {
    const box = $('tunnelsList');
    box.innerHTML = '';
    if (!list.length) { box.innerHTML = '<div class="muted">Aucun tunnel actif.</div>'; return; }
    for (const t of list) {
      const card = document.createElement('div');
      card.className = 'tunnel-card';
      const routeText = t.type === 'socks5'
        ? `SOCKS5 Proxy sur 127.0.0.1:${t.localPort}`
        : (t.type === 'remote' ? `Serveur:${t.remotePort} → 127.0.0.1:${t.localPort}` : `127.0.0.1:${t.localPort} → ${t.remoteHost}:${t.remotePort}`);
      card.innerHTML = `
        <div>
          <strong>[${(t.type || 'local').toUpperCase()}] ${escapeHtml(t.name || 'Tunnel')}</strong>
          <div class="tunnel-route">${escapeHtml(routeText)}</div>
        </div>
        <button class="btn-disconnect">Arrêter</button>
      `;
      card.querySelector('button').addEventListener('click', async () => renderTunnels(await api.stopTunnel(t.id)));
      box.appendChild(card);
    }
  }

  $('btnAddTunnel').addEventListener('click', async () => {
    try {
      const list = await api.startTunnel({
        type: $('tType').value,
        name: $('tName').value.trim() || 'Tunnel SSH',
        localPort: Number($('tLocalPort').value),
        remoteHost: $('tRemoteHost').value.trim() || '127.0.0.1',
        remotePort: Number($('tRemotePort').value)
      });
      renderTunnels(list);
    } catch (err) { alert(err.message || String(err)); }
  });

  // MARK: - Chat Serveur
  function isMyMessage(msg) {
    if (msg.senderId === settings.clientId) return true;
    const myNick = (settings.chatNickname || '').trim().toLowerCase();
    return Boolean(myNick && (msg.senderName || '').trim().toLowerCase() === myNick);
  }

  function renderChatRooms() {
    const box = $('chatRoomsList');
    box.innerHTML = '';
    for (const r of chatRooms) {
      const el = document.createElement('div');
      el.className = 'room-item' + (r.id === activeRoomId ? ' active' : '');
      el.innerHTML = `<span># ${escapeHtml(r.name)}</span>`;
      el.addEventListener('click', () => {
        activeRoomId = r.id;
        $('activeRoomTitle').textContent = `# ${r.name}`;
        $('chatInput').placeholder = `Message dans # ${r.name}…`;
        renderChatRooms();
        renderChatMessages();
      });
      box.appendChild(el);
    }
  }

  function renderChatPeers() {
    $('onlineTitle').textContent = `EN LIGNE (${chatPeers.length})`;
    const box = $('chatPeersList');
    box.innerHTML = '';
    for (const p of chatPeers) {
      const isMe = p.id === settings.clientId;
      const el = document.createElement('div');
      el.className = 'peer-item';
      el.innerHTML = `<span class="status-dot"></span><span>${escapeHtml(isMe ? `${p.name} (moi)` : p.name)}</span>`;
      box.appendChild(el);
    }
  }

  function formatTime(ts) {
    const d = new Date(ts * 1000);
    return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  }

  function renderChatMessages() {
    const box = $('chatMessages');
    const wasNearBottom = (box.scrollHeight - box.scrollTop - box.clientHeight) < 60;
    const prevScroll = box.scrollTop;
    box.innerHTML = '';
    if (!settings.chatEnabled) {
      const wrap = document.createElement('div');
      wrap.className = 'muted';
      wrap.style.margin = 'auto';
      wrap.style.textAlign = 'center';
      wrap.innerHTML = '<p>Le chat serveur est désactivé par défaut (stockage partagé dans /tmp, non chiffré de bout en bout).</p>';
      const btn = document.createElement('button');
      btn.className = 'btn-primary';
      btn.textContent = 'Activer le chat serveur';
      btn.addEventListener('click', async () => {
        if (api.setChatEnabled) await api.setChatEnabled(true);
        settings.chatEnabled = true;
        renderChatMessages();
      });
      wrap.appendChild(btn);
      box.appendChild(wrap);
      return;
    }
    const filtered = chatMessages.filter(m => (m.room || 'general') === activeRoomId);
    if (!filtered.length) {
      box.innerHTML = '<div class="muted" style="margin:auto">Aucun message dans ce groupe pour le moment.</div>';
      return;
    }
    for (const m of filtered) {
      const me = isMyMessage(m);
      const b = document.createElement('div');
      b.className = `bubble ${me ? 'me' : 'other'}`;
      const header = me ? `Moi (${m.senderName}) · ${formatTime(m.timestamp)}` : `${m.senderName} · ${formatTime(m.timestamp)}`;
      b.innerHTML = `<div class="b-meta">${escapeHtml(header)}</div><div>${escapeHtml(m.text)}</div>`;
      if (m.sharedPath) {
        const btn = document.createElement('button');
        btn.className = 'b-path';
        btn.textContent = `📁 Ouvrir ${m.sharedPath}`;
        btn.addEventListener('click', async () => {
          remotePath = m.sharedPath;
          switchTab('sftp');
          await refreshRemote();
        });
        b.appendChild(btn);
      }
      box.appendChild(b);
    }
    if (wasNearBottom) scrollChatBottom();
    else box.scrollTop = prevScroll;
  }

  function scrollChatBottom() { const box = $('chatMessages'); box.scrollTop = box.scrollHeight; }
  function updateUnreadBadge() {
    const badge = $('chatUnreadBadge');
    badge.textContent = String(unreadTotal);
    badge.classList.toggle('hidden', unreadTotal <= 0);
  }

  async function sendChat() {
    const txt = $('chatInput').value.trim();
    if (!txt) return;
    $('chatInput').value = '';
    await api.sendChat({ text: txt, room: activeRoomId });
  }

  $('btnSendChat').addEventListener('click', sendChat);
  $('chatInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') sendChat(); });
  $('btnSharePath').addEventListener('click', async () => {
    const txt = $('chatInput').value.trim() || 'Dossier partagé sur le serveur :';
    $('chatInput').value = '';
    await api.sendChat({ text: txt, room: activeRoomId, sharedPath: remotePath });
  });
  $('chatNickInput').addEventListener('change', async (e) => {
    settings = await api.saveSettings({ chatNickname: e.target.value.trim() || 'Utilisateur' });
    renderChatMessages();
  });

  $('btnNewRoom').addEventListener('click', () => {
    $('newRoomName').value = '';
    $('newRoomModal').classList.remove('hidden');
    $('newRoomName').focus();
  });
  $('btnCancelRoom').addEventListener('click', () => $('newRoomModal').classList.add('hidden'));
  $('btnConfirmRoom').addEventListener('click', async () => {
    const name = $('newRoomName').value.trim();
    if (!name) return;
    $('newRoomModal').classList.add('hidden');
    try { activeRoomId = await api.createRoom({ name, icon: 'code' }); }
    catch (err) { alert(err.message || String(err)); }
  });

  // MARK: - Tiroir inférieur (Transferts / Console SSH / Journal SFTP)
  let activeDrawerTab = 'transfers';
  const transfersMap = new Map();

  function appendLog(tag, message) {
    const out = $('sftpLogOut');
    if (!out) return;
    const t = new Date().toLocaleTimeString('fr-FR', { hour12: false });
    out.textContent += `\n[${t}] [${tag}] ${message}`;
    out.scrollTop = out.scrollHeight;
  }

  function renderTransfers() {
    const list = Array.from(transfersMap.values()).reverse();
    $('transferCount').textContent = String(list.length);
    const box = $('transfersList');
    if (!list.length) {
      box.innerHTML = '<div class="muted" style="padding:8px">Aucun transfert en cours ou terminé.</div>';
      return;
    }
    box.innerHTML = '';
    for (const tr of list) {
      const row = document.createElement('div');
      row.className = 'transfer-item';
      row.innerHTML = `
        <span>${tr.direction === 'up' ? '⬆️' : '⬇️'} ${escapeHtml(tr.name)}</span>
        <div class="progress-track"><div class="progress-fill" style="width:${tr.pct}%"></div></div>
        <span class="right">${tr.done ? '✅ Terminé' : `${tr.pct}%`}</span>
      `;
      box.appendChild(row);
    }
  }

  document.querySelectorAll('.dtab').forEach(btn => {
    btn.addEventListener('click', () => {
      activeDrawerTab = btn.dataset.dtab;
      document.querySelectorAll('.dtab').forEach(b => b.classList.toggle('active', b === btn));
      document.querySelectorAll('.dpane').forEach(p => p.classList.toggle('active', p.id === `dpane-${activeDrawerTab}`));
      $('drawerBody').classList.remove('collapsed');
      $('btnToggleDrawer').textContent = '▾';
    });
  });

  $('btnToggleDrawer').addEventListener('click', () => {
    const collapsed = $('drawerBody').classList.toggle('collapsed');
    $('btnToggleDrawer').textContent = collapsed ? '▴' : '▾';
  });

  $('btnClearDrawer').addEventListener('click', () => {
    if (activeDrawerTab === 'transfers') { transfersMap.clear(); renderTransfers(); }
    else if (activeDrawerTab === 'quickssh') { $('quickSshOut').textContent = '[MacVise Console] Effacé.'; }
    else { $('sftpLogOut').textContent = '[MacVise] Journal effacé.'; }
  });

  async function runQuickSsh() {
    const cmd = $('quickSshInput').value.trim();
    if (!cmd) return;
    $('quickSshInput').value = '';
    const out = $('quickSshOut');
    out.textContent += `\n$ ${cmd}`;
    try {
      const res = await api.execQuick(remotePath, cmd);
      if (res.stdout) out.textContent += `\n${res.stdout.trimEnd()}`;
      if (res.stderr) out.textContent += `\n${res.stderr.trimEnd()}`;
    } catch (err) {
      out.textContent += `\n⚠️ ${err.message || err}`;
    }
    out.scrollTop = out.scrollHeight;
  }
  $('btnQuickSshRun').addEventListener('click', runQuickSsh);
  $('quickSshInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') runQuickSsh(); });

  // MARK: - Événements temps réel
  api.on('term:data', (data) => { if (term) term.write(data); });
  api.on('ssh:disconnected', onDisconnected);
  api.on('ssh:error', (msg) => { appendLog('Erreur', msg); alert(msg); });
  api.on('log:entry', ({ tag, message }) => appendLog(tag, message));
  api.on('transfer:progress', ({ id, name, direction, pct, done }) => {
    const key = id || `${direction}_${name}`;
    const prev = transfersMap.get(key);
    transfersMap.set(key, { id: key, name, direction, pct, done: Boolean(done) });
    renderTransfers();
    if (done && (!prev || !prev.done)) {
      appendLog('Transfert', `✅ Terminé (${direction === 'up' ? 'Upload' : 'Download'}) : ${name}`);
    }
    $('transferBar').classList.remove('hidden');
    $('transferText').textContent = `${direction === 'up' ? '⬆️ Envoi' : '⬇️ Téléchargement'} : ${name} (${pct}%)`;
    $('transferFill').style.width = `${pct}%`;
    if (done) setTimeout(() => $('transferBar').classList.add('hidden'), 1800);
  });
  api.on('chat:update', ({ rooms, peers, messages, newFromOthers }) => {
    chatRooms = rooms;
    chatPeers = peers;
    chatMessages = messages;
    if (newFromOthers > 0 && activeTab !== 'chat') {
      unreadTotal += newFromOthers;
      updateUnreadBadge();
    }
    renderChatRooms();
    renderChatPeers();
    renderChatMessages();
  });

  function escapeHtml(s) {
    return String(s || '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  // MARK: - v1.0.7 : Coffre .macvise, Import FileZilla / SSH Config, Keygen, HUD Serveur, Bookmarks & Éditeur de code

  // 1. Modale Import / Export (.macvise, FileZilla, ~/.ssh/config)
  $('btnOpenVault').addEventListener('click', () => {
    $('vaultStatus').textContent = '';
    $('vaultModal').classList.remove('hidden');
  });
  $('btnCloseVault').addEventListener('click', () => $('vaultModal').classList.add('hidden'));

  $('btnImportFileZilla').addEventListener('click', async () => {
    try {
      const res = await api.importFileZilla();
      if (res.canceled) return;
      if (res.profiles) { profiles = res.profiles; renderProfiles(); }
      $('vaultStatus').textContent = res.added > 0
        ? `✅ ${res.added} serveur(s) importé(s) depuis FileZilla !`
        : 'ℹ️ Aucun nouveau serveur trouvé dans ce fichier XML.';
    } catch (err) { $('vaultStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  $('btnImportSSHConfig').addEventListener('click', async () => {
    try {
      const res = await api.importSSHConfig();
      if (res.profiles) { profiles = res.profiles; renderProfiles(); }
      $('vaultStatus').textContent = res.added > 0
        ? `✅ ${res.added} serveur(s) importé(s) depuis ~/.ssh/config !`
        : 'ℹ️ Aucun nouveau serveur trouvé dans ~/.ssh/config.';
    } catch (err) { $('vaultStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  $('btnExportVault').addEventListener('click', async () => {
    const pass = $('vaultPassInput').value;
    if (!pass || pass.length < 4) { $('vaultStatus').textContent = '⚠️ Mot de passe min. 4 caractères.'; return; }
    try {
      const res = await api.exportVault(pass);
      if (!res.canceled) $('vaultStatus').textContent = `✅ Coffre-fort chiffré enregistré : ${res.path}`;
    } catch (err) { $('vaultStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  $('btnImportVault').addEventListener('click', async () => {
    const pass = $('vaultPassInput').value;
    if (!pass || pass.length < 4) { $('vaultStatus').textContent = '⚠️ Saisissez le mot de passe du coffre.'; return; }
    try {
      const res = await api.importVault(pass);
      if (res.canceled) return;
      if (res.profiles) { profiles = res.profiles; renderProfiles(); }
      $('vaultStatus').textContent = `✅ ${res.added} nouveau(x) serveur(s) importé(s) avec leurs mots de passe !`;
    } catch (err) { $('vaultStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  // 2. Modale Gestionnaire de Clés SSH (Ed25519 / RSA 4096 + ssh-copy-id)
  let lastGeneratedPubKey = '';
  $('btnOpenKeyManager').addEventListener('click', () => {
    $('keyStatus').textContent = '';
    $('keyManagerModal').classList.remove('hidden');
  });
  $('btnCloseKeyManager').addEventListener('click', () => $('keyManagerModal').classList.add('hidden'));

  $('keyAlgoSelect').addEventListener('change', () => {
    $('keyNameInput').value = $('keyAlgoSelect').value === 'rsa' ? 'id_rsa_macvise' : 'id_ed25519_macvise';
  });

  $('btnGenerateKey').addEventListener('click', async () => {
    try {
      const res = await api.generateSSHKey($('keyNameInput').value, $('keyAlgoSelect').value);
      $('keyStatus').textContent = res.message;
      if (res.success && res.publicKey) {
        lastGeneratedPubKey = res.publicKey;
        $('keyPubOut').textContent = res.publicKey;
        $('keyResultWrap').classList.remove('hidden');
        $('fKeyPath').value = res.privatePath;
      }
    } catch (err) { $('keyStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  $('btnCopyPubKey').addEventListener('click', async () => {
    if (!lastGeneratedPubKey) return;
    try {
      await navigator.clipboard.writeText(lastGeneratedPubKey);
      $('keyStatus').textContent = '✅ Clé publique copiée dans le presse-papiers !';
    } catch {}
  });

  $('btnInstallPubKey').addEventListener('click', async () => {
    if (!lastGeneratedPubKey) return;
    try {
      await api.installPublicKey(lastGeneratedPubKey);
      $('keyStatus').textContent = '✅ Clé installée dans ~/.ssh/authorized_keys sur le serveur !';
    } catch (err) { $('keyStatus').textContent = '⚠️ ' + (err.message || err); }
  });

  // 3. Barre de Favoris de dossiers SFTP (Bookmarks)
  function getActiveProfileObj() {
    return profiles.find(p => p.id === selectedProfileId) || null;
  }

  function renderRemoteBookmarks() {
    const bar = $('remoteBookmarksBar');
    if (!bar) return;
    const p = getActiveProfileObj();
    const list = (p && Array.isArray(p.remoteBookmarks) && p.remoteBookmarks.length)
      ? p.remoteBookmarks
      : ['/', '/home', '/var/www'];

    bar.innerHTML = '';
    const pinBtn = document.createElement('button');
    pinBtn.className = 'bm-chip pin';
    pinBtn.textContent = list.includes(remotePath) ? '★ Épinglé' : '☆ Épingler';
    pinBtn.title = 'Ajouter ce dossier aux favoris du serveur';
    pinBtn.addEventListener('click', async () => {
      if (!remotePath) return;
      if (!list.includes(remotePath)) {
        const next = [...list, remotePath];
        if (p) {
          profiles = await api.updateProfileBookmarks(p.id, next);
        }
        renderRemoteBookmarks();
      }
    });
    bar.appendChild(pinBtn);

    for (const bm of list) {
      const chip = document.createElement('button');
      chip.className = 'bm-chip' + (bm === remotePath ? ' active' : '');
      const parts = bm.split('/').filter(Boolean);
      chip.textContent = '📁 ' + (parts.length ? parts[parts.length - 1] : '/');
      chip.title = bm + ' (clic droit pour retirer)';
      chip.addEventListener('click', () => loadRemoteDir(bm));
      chip.addEventListener('contextmenu', async (e) => {
        e.preventDefault();
        if (!p) return;
        const next = list.filter(x => x !== bm);
        profiles = await api.updateProfileBookmarks(p.id, next);
        renderRemoteBookmarks();
      });
      bar.appendChild(chip);
    }
  }

  const origRemoteInputObserver = new MutationObserver(() => renderRemoteBookmarks());
  const remoteListEl = $('remoteFileList');
  if (remoteListEl) origRemoteInputObserver.observe(remoteListEl, { childList: true });

  // 4. Éditeur de Code Intégré avec Coloration Syntaxique + Ctrl+S
  let codeEditorRemotePath = '';
  let codeEditorLoaded = false;

  function highlightCodeHTML(code) {
    const tokenRe = /("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\/\/[^\n]*|#[^\n]*|\b(?:function|return|if|else|for|while|const|let|var|class|import|export|async|await|try|catch|def|echo|true|false|null|RewriteEngine|RewriteCond|RewriteRule|Header|Options|server|location|proxy_pass)\b|\b\d+(?:\.\d+)?\b)/g;
    let out = '';
    let last = 0;
    let m;
    while ((m = tokenRe.exec(code)) !== null) {
      out += escapeHtml(code.slice(last, m.index));
      const tok = m[0];
      let cls = 'hl-kw';
      if (tok.startsWith('"') || tok.startsWith("'")) cls = 'hl-str';
      else if (tok.startsWith('//') || tok.startsWith('#')) cls = 'hl-cmt';
      else if (/^\d/.test(tok)) cls = 'hl-num';
      out += `<span class="${cls}">${escapeHtml(tok)}</span>`;
      last = tokenRe.lastIndex;
    }
    out += escapeHtml(code.slice(last));
    return out + '\n';
  }

  function syncCodeHighlight() {
    const val = $('codeEditorInput').value;
    $('codeEditorHighlight').innerHTML = highlightCodeHTML(val);
    const lines = Math.max(1, val.split('\n').length);
    $('codeEditorMeta').textContent = `${lines} lignes · ${val.length} caractères · UTF-8`;
  }

  $('codeEditorInput').addEventListener('input', syncCodeHighlight);
  $('codeEditorInput').addEventListener('scroll', () => {
    $('codeEditorHighlight').scrollTop = $('codeEditorInput').scrollTop;
    $('codeEditorHighlight').scrollLeft = $('codeEditorInput').scrollLeft;
  });

  async function saveCodeEditor() {
    if (!codeEditorRemotePath || !codeEditorLoaded) return;
    $('codeEditorStatus').textContent = 'Enregistrement…';
    try {
      await api.writeRemoteText(codeEditorRemotePath, $('codeEditorInput').value);
      $('codeEditorStatus').textContent = '✅ Enregistré sur le serveur';
      await loadRemoteDir(remotePath);
    } catch (err) {
      $('codeEditorStatus').textContent = '⚠️ ' + (err.message || err);
    }
  }

  $('btnCodeEditorSave').addEventListener('click', saveCodeEditor);
  $('btnCloseCodeEditor').addEventListener('click', () => {
    codeEditorLoaded = false;
    $('codeEditorModal').classList.add('hidden');
  });
  $('codeEditorInput').addEventListener('keydown', (e) => {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
      e.preventDefault();
      saveCodeEditor();
    }
  });

  $('btnRemoteCodeEdit').addEventListener('click', async () => {
    if (!selectedRemote || selectedRemote.isDir) {
      alert('Sélectionnez un fichier distant à éditer.');
      return;
    }
    codeEditorRemotePath = selectedRemote.path;
    codeEditorLoaded = false;
    $('btnCodeEditorSave').disabled = true;
    $('codeEditorTitle').textContent = `💻 ${selectedRemote.name}`;
    $('codeEditorPath').textContent = selectedRemote.path;
    $('codeEditorStatus').textContent = 'Chargement…';
    $('codeEditorInput').value = '';
    $('codeEditorHighlight').innerHTML = '';
    $('codeEditorModal').classList.remove('hidden');
    try {
      const res = await api.readRemoteText(selectedRemote.path);
      $('codeEditorInput').value = res.content || '';
      codeEditorLoaded = true;
      $('btnCodeEditorSave').disabled = false;
      syncCodeHighlight();
      $('codeEditorStatus').textContent = '';
    } catch (err) {
      codeEditorLoaded = false;
      $('btnCodeEditorSave').disabled = true;
      $('codeEditorStatus').textContent = '⚠️ ' + (err.message || err);
    }
  });

  // 5. Moniteur Serveur Temps Réel (HUD CPU / RAM / Disque / Uptime)
  async function refreshServerHud() {
    if ($('workspaceView').classList.contains('hidden')) return;
    try {
      const t = await api.fetchTelemetry();
      if (!t) {
        $('serverHudBar').classList.add('hidden');
        return;
      }
      $('serverHudBar').classList.remove('hidden');
      $('hudHost').textContent = t.hostname || 'serveur';
      $('hudCpu').textContent = t.cpuLoad || '—';
      $('hudRam').textContent = `${t.ramText} (${Math.round(t.ramPercent)}%)`;
      $('hudDisk').textContent = `${t.diskText} (${Math.round(t.diskPercent)}%)`;
      $('hudUptime').textContent = t.uptime ? `⏱ ${t.uptime}` : '';
    } catch {}
  }

  $('btnHudRefresh').addEventListener('click', refreshServerHud);
  setInterval(() => {
    if (!$('workspaceView').classList.contains('hidden') && activeTab === 'terminal') {
      refreshServerHud();
    }
  }, 10000);

  document.querySelectorAll('.tab-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      if (btn.getAttribute('data-tab') === 'terminal') refreshServerHud();
    });
  });

  renderProfiles();
})();
