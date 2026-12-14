'use strict';

(function initEasterEggs() {
  const KONAMI = ['ArrowUp', 'ArrowUp', 'ArrowDown', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'ArrowLeft', 'ArrowRight', 'b', 'a'];
  let pos = 0;

  window.addEventListener('keydown', (e) => {
    const k = e.key.length === 1 ? e.key.toLowerCase() : e.key;
    if (k === KONAMI[pos]) {
      pos++;
      if (pos === KONAMI.length) {
        pos = 0;
        window.launchMatrixRain();
      }
    } else {
      pos = k === KONAMI[0] ? 1 : 0;
    }
  });

  window.launchMatrixRain = function () {
    if (document.getElementById('matrixOverlay')) return;
    const overlay = document.createElement('div');
    overlay.id = 'matrixOverlay';
    overlay.style.cssText = 'position:fixed;inset:0;z-index:9999;background:#000;cursor:pointer;';
    const canvas = document.createElement('canvas');
    canvas.width = window.innerWidth;
    canvas.height = window.innerHeight;
    overlay.appendChild(canvas);
    const hint = document.createElement('div');
    hint.textContent = 'WAKE UP, NEO… (Cliquez ou Échap pour fermer)';
    hint.style.cssText = 'position:fixed;bottom:24px;left:50%;transform:translateX(-50%);color:#22c55e;font-family:Consolas,monospace;font-size:13px;background:rgba(0,0,0,0.75);padding:8px 16px;border:1px solid #22c55e;border-radius:8px;';
    overlay.appendChild(hint);
    document.body.appendChild(overlay);

    const ctx = canvas.getContext('2d');
    const cols = Math.floor(canvas.width / 16);
    const drops = Array(cols).fill(1);
    const chars = '01アイウエオカキクケコMACVISESSHSFTP';

    const timer = setInterval(() => {
      ctx.fillStyle = 'rgba(0, 0, 0, 0.06)';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.fillStyle = '#24e652';
      ctx.font = '15px Consolas, monospace';
      for (let i = 0; i < drops.length; i++) {
        const ch = chars[Math.floor(Math.random() * chars.length)];
        ctx.fillText(ch, i * 16, drops[i] * 16);
        if (drops[i] * 16 > canvas.height && Math.random() > 0.975) drops[i] = 0;
        drops[i]++;
      }
    }, 40);

    const close = () => { clearInterval(timer); overlay.remove(); window.removeEventListener('keydown', esc); };
    const esc = (e) => { if (e.key === 'Escape') close(); };
    overlay.addEventListener('click', close);
    window.addEventListener('keydown', esc);
  };

  window.launchSnakeSSH = function () {
    if (document.getElementById('snakeOverlay')) return;
    const overlay = document.createElement('div');
    overlay.id = 'snakeOverlay';
    overlay.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgba(0,0,0,0.82);display:flex;align-items:center;justify-content:center;';
    overlay.innerHTML = `
      <div style="background:#0c1118;border:1px solid #24e652;border-radius:14px;padding:18px;text-align:center;color:#e6edf5;font-family:Consolas,monospace;">
        <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:10px">
          <strong>🐍 Snake SSH</strong>
          <span id="snakeScore">Score: 0</span>
          <button id="snakeClose" style="background:none;border:none;color:#f87171;cursor:pointer;font-size:15px">✕</button>
        </div>
        <canvas id="snakeCanvas" width="360" height="360" style="background:#04080d;border:1px solid #1f3326;border-radius:8px"></canvas>
        <div style="font-size:11px;color:#8a97a8;margin-top:8px">Flèches directionnelles pour jouer · Échap pour quitter</div>
      </div>`;
    document.body.appendChild(overlay);

    const ctx = document.getElementById('snakeCanvas').getContext('2d');
    const grid = 18;
    let snake = [{ x: 10, y: 10 }];
    let dir = { x: 1, y: 0 };
    let food = { x: 15, y: 10 };
    let score = 0;

    const onKey = (e) => {
      if (e.key === 'Escape') return close();
      if (e.key === 'ArrowUp' && dir.y === 0) dir = { x: 0, y: -1 };
      if (e.key === 'ArrowDown' && dir.y === 0) dir = { x: 0, y: 1 };
      if (e.key === 'ArrowLeft' && dir.x === 0) dir = { x: -1, y: 0 };
      if (e.key === 'ArrowRight' && dir.x === 0) dir = { x: 1, y: 0 };
    };
    window.addEventListener('keydown', onKey);

    const loop = setInterval(() => {
      const head = { x: (snake[0].x + dir.x + 20) % 20, y: (snake[0].y + dir.y + 20) % 20 };
      if (snake.some(s => s.x === head.x && s.y === head.y)) {
        snake = [{ x: 10, y: 10 }]; score = 0;
      } else {
        snake.unshift(head);
        if (head.x === food.x && head.y === food.y) {
          score += 10;
          food = { x: Math.floor(Math.random() * 20), y: Math.floor(Math.random() * 20) };
        } else {
          snake.pop();
        }
      }
      document.getElementById('snakeScore').textContent = `Score: ${score}`;
      ctx.fillStyle = '#04080d'; ctx.fillRect(0, 0, 360, 360);
      ctx.fillStyle = '#ff38d1'; ctx.fillRect(food.x * grid + 2, food.y * grid + 2, grid - 4, grid - 4);
      ctx.fillStyle = '#24e652';
      snake.forEach(s => ctx.fillRect(s.x * grid + 1, s.y * grid + 1, grid - 2, grid - 2));
    }, 110);

    const close = () => { clearInterval(loop); window.removeEventListener('keydown', onKey); overlay.remove(); };
    document.getElementById('snakeClose').addEventListener('click', close);
  };

  window.launchHackerHollywood = function (hostLabel) {
    if (document.getElementById('hackerOverlay')) return;
    const overlay = document.createElement('div');
    overlay.id = 'hackerOverlay';
    overlay.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgba(0,8,0,0.92);display:flex;align-items:center;justify-content:center;font-family:Consolas,monospace;color:#24e652;';
    overlay.innerHTML = `
      <div style="width:620px;max-width:92vw;background:#030c03;border:2px solid #24e652;border-radius:12px;padding:20px;box-shadow:0 0 40px rgba(36,230,82,0.35);">
        <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
          <strong>💀 MAINFRAME INFILTRATION — ${String(hostLabel || 'GIBSON').toUpperCase()}</strong>
          <button id="hackClose" style="background:none;border:none;color:#f87171;cursor:pointer;font-size:16px">✕</button>
        </div>
        <pre id="hackLog" style="height:210px;overflow:auto;background:#010601;padding:12px;border:1px solid #14532d;border-radius:8px;font-size:12px;margin:0 0 12px 0"></pre>
        <div style="height:10px;background:#0a260a;border-radius:999px;overflow:hidden"><div id="hackBar" style="height:100%;width:0%;background:#24e652;transition:width 0.2s"></div></div>
        <div id="hackStatus" style="margin-top:10px;font-weight:700;text-align:center">BYPASSING GIBSON FIREWALL…</div>
      </div>`;
    document.body.appendChild(overlay);

    const lines = [
      '> Initializing quantum SSH bypass…',
      '> Spoofing MAC address: DE:AD:BE:EF:42:00',
      '> Craking 4096-bit RSA key with floppy disk…',
      '> Injecting mainframe payload into /dev/coffee…',
      '> Bypassing FBI/CIA/NASA triple firewall [OK]',
      '> Downloading secret_cat_memes.tar.gz (99.9%)…',
      '> ACCESS GRANTED — Welcome, Zero Cool.'
    ];
    let i = 0;
    const logEl = document.getElementById('hackLog');
    const barEl = document.getElementById('hackBar');
    const stEl = document.getElementById('hackStatus');
    const t = setInterval(() => {
      if (i < lines.length) {
        logEl.textContent += (i ? '\n' : '') + lines[i];
        logEl.scrollTop = logEl.scrollHeight;
        i++;
        barEl.style.width = `${Math.round((i / lines.length) * 100)}%`;
        if (i === lines.length) stEl.textContent = '✅ ACCESS GRANTED (Cliquez ✕ ou Échap)';
      } else {
        clearInterval(t);
      }
    }, 420);
    const close = () => { clearInterval(t); window.removeEventListener('keydown', esc); overlay.remove(); };
    const esc = (e) => { if (e.key === 'Escape') close(); };
    window.addEventListener('keydown', esc);
    document.getElementById('hackClose').addEventListener('click', close);
  };

  window.launchMarsRover = function () {
    if (document.getElementById('marsOverlay')) return;
    const replies = [
      '🤖 Perseverance : « Reçu 5/5 ! J’ai encore les roues pleines de poussière rouge. »',
      '📡 Houston : « On a trouvé un vieux câble RJ45 Cat5 dans le cratère Jezero ! » 🔌',
      '🛸 Alerte Radar : « Objet non identifié repéré… ah non, c’est juste un caillou. »',
      '🌡️ Météo Mars : « -63 °C, léger vent solaire. Pense à ta petite laine ! »',
      '📶 Wi-Fi Martien : « Mot de passe récupéré : redplanet42 (1 barre de réseau). »',
      '📸 Perseverance : « Selfie envoyé vers la Terre — arrivée prévue dans 14 min 22 s ! »'
    ];
    let idx = 0;
    const overlay = document.createElement('div');
    overlay.id = 'marsOverlay';
    overlay.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgba(15,5,2,0.88);display:flex;align-items:center;justify-content:center;font-family:Consolas,monospace;color:#ffe6d5;';
    overlay.innerHTML = `
      <div style="width:560px;max-width:92vw;background:#1c0a04;border:2px solid #fb923c;border-radius:14px;padding:20px;">
        <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:10px">
          <strong>🚀 SSH Deep Space Network — Perseverance (Mars)</strong>
          <button id="marsClose" style="background:none;border:none;color:#fb923c;cursor:pointer;font-size:16px">✕</button>
        </div>
        <div style="font-size:11.5px;color:#fdba74;margin-bottom:10px">Distance : 225 000 000 km · Ping : 862 000 ms · Liaison DSN active</div>
        <pre id="marsLog" style="height:170px;overflow:auto;background:#0e0401;padding:12px;border:1px solid #7c2d12;border-radius:8px;font-size:12px;white-space:pre-wrap;">📡 Liaison établie avec Perseverance (Cratère Jezero)…</pre>
        <div style="display:flex;gap:8px;margin-top:10px">
          <button id="marsPing" style="flex:1;background:#fb923c;color:#1c0a04;border:none;border-radius:8px;padding:8px;font-weight:700;cursor:pointer">Envoyer une commande au Rover 📡</button>
        </div>
      </div>`;
    document.body.appendChild(overlay);
    document.getElementById('marsPing').addEventListener('click', () => {
      const log = document.getElementById('marsLog');
      log.textContent += '\n\n' + replies[idx % replies.length];
      idx++;
      log.scrollTop = log.scrollHeight;
    });
    const close = () => { window.removeEventListener('keydown', esc); overlay.remove(); };
    const esc = (e) => { if (e.key === 'Escape') close(); };
    window.addEventListener('keydown', esc);
    document.getElementById('marsClose').addEventListener('click', close);
  };

  window.launchMomJordan = function () {
    if (document.getElementById('momOverlay')) return;
    const quotes = [
      '« T’as pensé à manger des légumes ce midi ? Pas que des pâtes j’espère ! » 🥦🍝',
      '« Prends une veste en sortant, le vent est traître aujourd’hui ! » 🧥🌬️',
      '« J’ai cliqué sur un bouton et Internet a disparu sur l’ordi du salon, tu pourras regarder ? » 🖥️😅',
      '« Arrête de pirater la NASA et appelle ta mère, ça fait 3 jours ! » 📞❤️',
      '« Bois de l’eau, le café c’est pas de l’hydratation Jordan ! » 💧☕',
      '« Bisous mon chéri, je suis trop fière de toi même si je comprends rien à tes écrans verts ! » 💕🟢'
    ];
    let q = 0;
    const overlay = document.createElement('div');
    overlay.id = 'momOverlay';
    overlay.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgba(16,4,22,0.86);display:flex;align-items:center;justify-content:center;';
    overlay.innerHTML = `
      <div style="width:480px;max-width:92vw;background:#1e0b26;border:2px solid #ff38d1;border-radius:16px;padding:22px;text-align:center;color:#faeaff;">
        <div style="font-size:34px;margin-bottom:6px">💐❤️</div>
        <h3 style="margin-bottom:6px">Coucou Jordan, c’est maman !</h3>
        <div style="font-family:Consolas,monospace;font-size:11px;color:#ff8ae6;margin-bottom:14px">maman@maison:~$ ssh -p 22 jordan@pc-windows --force-bisou</div>
        <p id="momQuote" style="font-size:14px;line-height:1.5;background:rgba(255,56,209,0.12);padding:14px;border-radius:10px;margin-bottom:16px">${quotes[0]}</p>
        <div style="display:flex;gap:8px;justify-content:center">
          <button id="momNext" style="background:#ff38d1;color:#051014;border:none;border-radius:8px;padding:8px 14px;font-weight:700;cursor:pointer">Un autre message 💌</button>
          <button id="momClose" style="background:#331542;color:#fff;border:1px solid #ff38d1;border-radius:8px;padding:8px 14px;cursor:pointer">Bisous maman</button>
        </div>
      </div>`;
    document.body.appendChild(overlay);
    document.getElementById('momNext').addEventListener('click', () => {
      q = (q + 1) % quotes.length;
      document.getElementById('momQuote').textContent = quotes[q];
    });
    const close = () => { window.removeEventListener('keydown', esc); overlay.remove(); };
    const esc = (e) => { if (e.key === 'Escape') close(); };
    window.addEventListener('keydown', esc);
    document.getElementById('momClose').addEventListener('click', close);
  };
})();
