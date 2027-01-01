/* ChatNUS · jembatan UI untuk Alight Motion (iframe overlay) + Muse AI Pool manager.
 * Dimuat di halaman utama ChatNUS (public/index.html) setelah script utama.
 *   window.NUSAlight.open()      → buka editor Alight Motion layar penuh
 *   window.NUSAlight.close()
 *   window.NUSMusePool.open()    → kelola pool akun Muse (/api/muse/pool*)
 */
(function () {
  'use strict';
  if (window.NUSAlight && window.NUSAlight.__bridge) { /* sudah dimuat */ }

  function esc(v) {
    return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  /* ============================================================
   *  Bagian 1 — Alight Motion iframe overlay
   * ============================================================ */
  var alight = { timer: 0, prevOverflow: '', bound: false };

  function resolveConn() {
    var url = location.origin, tok = '';
    try {
      if (window.NUSCONN && typeof window.NUSCONN.cfg === 'function') {
        var c = window.NUSCONN.cfg();
        if (c) { if (c.url) url = c.url; if (c.tok) tok = c.tok; }
      }
    } catch (e) { /* ignore */ }
    try {
      if (!tok && window.__NUS_BOOT) {
        if (window.__NUS_BOOT.token) tok = window.__NUS_BOOT.token;
        if (window.__NUS_BOOT.url && !tok) url = window.__NUS_BOOT.url;
      }
    } catch (e) { /* ignore */ }
    try {
      if (!tok && window.NUSWS && typeof window.NUSWS.resolve === 'function') {
        var x = window.NUSWS.resolve(null);
        if (x && typeof x === 'object' && !x.then) { if (x.tok) tok = x.tok; if (x.url && !tok) url = x.url; }
      }
    } catch (e) { /* ignore */ }
    return { url: url, tok: tok };
  }

  function sendAlightCfg() {
    var frame = document.getElementById('nusAlightFrame');
    if (!frame || !frame.contentWindow) return;
    try {
      var c = resolveConn();
      frame.contentWindow.postMessage({ type: 'nus-alight-config', url: location.origin, token: c.tok || '' }, location.origin);
    } catch (e) { /* ignore */ }
  }

  function bindAlightMessages() {
    if (alight.bound) return;
    alight.bound = true;
    window.addEventListener('message', function (ev) {
      if (ev.origin !== location.origin) return;
      var d = ev.data;
      if (!d || typeof d !== 'object') return;
      if (d.type === 'nus-alight-ready') {
        sendAlightCfg();
        setTimeout(sendAlightCfg, 120);
        if (alight.timer) { clearInterval(alight.timer); alight.timer = 0; }
      } else if (d.type === 'nus-alight-close') {
        NUSAlight.close();
      }
    });
  }

  function openAlight() {
    bindAlightMessages();
    var old = document.getElementById('nusAlightOverlay');
    if (old) old.remove();

    var ov = document.createElement('div');
    ov.id = 'nusAlightOverlay';
    ov.style.cssText = 'position:fixed;inset:0;z-index:99980;background:#07080c;display:flex;flex-direction:column;font-family:"Segoe UI",Inter,system-ui,sans-serif';
    ov.innerHTML =
      '<div style="display:flex;align-items:center;gap:8px;padding:5px 12px;background:#0d0f16;border-bottom:1px solid rgba(255,255,255,.08);color:#eef0f6;font-size:12.5px;font-weight:600;flex:none">' +
        '<span style="width:22px;height:22px;border-radius:7px;display:grid;place-items:center;background:conic-gradient(from 210deg,#7c5cff,#ff4d8d,#ffb347,#35d0ba,#7c5cff);font-size:12px">◈</span>' +
        '<span>Alight Motion</span>' +
        '<span style="color:#35d0ba;font-size:10.5px;font-weight:600;border:1px solid rgba(53,208,186,.35);border-radius:99px;padding:1px 7px">ChatNUS</span>' +
        '<span style="flex:1"></span>' +
        '<button id="nusAlightClose" type="button" title="Tutup editor (kembali ke ChatNUS)" style="cursor:pointer;font:inherit;font-size:11.5px;font-weight:600;color:#eef0f6;background:rgba(255,255,255,.06);border:1px solid rgba(255,255,255,.16);border-radius:7px;padding:3px 10px">✕ Tutup</button>' +
      '</div>' +
      '<iframe id="nusAlightFrame" title="Alight Motion Editor" allow="autoplay; clipboard-write; clipboard-read; fullscreen; microphone" style="flex:1;border:0;width:100%;height:100%;background:#0a0b10"></iframe>';
    document.body.appendChild(ov);

    var closeBtn = document.getElementById('nusAlightClose');
    if (closeBtn) closeBtn.addEventListener('click', function () { NUSAlight.close(); });

    var frame = document.getElementById('nusAlightFrame');
    frame.addEventListener('load', function () { sendAlightCfg(); setTimeout(sendAlightCfg, 250); });
    frame.src = '/alight-motion/index.html?embed=' + Date.now();

    alight.prevOverflow = document.documentElement.style.overflow || '';
    document.documentElement.style.overflow = 'hidden';

    if (alight.timer) clearInterval(alight.timer);
    var tries = 0;
    alight.timer = setInterval(function () {
      tries++;
      sendAlightCfg();
      if (tries >= 14) { clearInterval(alight.timer); alight.timer = 0; }
    }, 600);
    return ov;
  }

  function closeAlight() {
    var ov = document.getElementById('nusAlightOverlay');
    if (ov) ov.remove();
    if (alight.timer) { clearInterval(alight.timer); alight.timer = 0; }
    document.documentElement.style.overflow = alight.prevOverflow || '';
  }

  window.NUSAlight = {
    __bridge: true,
    open: openAlight,
    close: closeAlight,
    isOpen: function () { return !!document.getElementById('nusAlightOverlay'); }
  };

  /* ============================================================
   *  Bagian 2 — Muse AI Pool manager (opsional, dari plugin list)
   * ============================================================ */
  var pool = { view: null, msg: '', msgKind: '', shareText: '', bound: false };

  function poolToken() {
    try {
      if (window.NUSCONN && typeof window.NUSCONN.cfg === 'function') {
        var c = window.NUSCONN.cfg();
        if (c && c.tok) return c.tok;
      }
    } catch (e) { /* ignore */ }
    try { if (window.__NUS_BOOT && window.__NUS_BOOT.token) return window.__NUS_BOOT.token; } catch (e) { /* ignore */ }
    return '';
  }

  function poolApi(path, method, body) {
    var headers = {};
    var tok = poolToken();
    if (tok) headers['Authorization'] = 'Bearer ' + tok;
    var payload;
    if (body !== undefined && body !== null) { headers['Content-Type'] = 'application/json'; payload = JSON.stringify(body); }
    return fetch('/api/muse/pool' + (path || ''), { method: method || 'GET', headers: headers, body: payload }).then(function (res) {
      var ct = res.headers.get('content-type') || '';
      var parse = ct.indexOf('json') >= 0 ? res.json().catch(function () { return null; }) : res.text().catch(function () { return ''; });
      return parse.then(function (data) {
        if (!res.ok) throw new Error((data && data.error) || (typeof data === 'string' && data.slice(0, 160)) || ('HTTP ' + res.status));
        return data || {};
      });
    });
  }

  function poolSay(msg, kind) { pool.msg = msg || ''; pool.msgKind = kind || ''; }

  function injectPoolStyle() {
    if (document.getElementById('nusPoolStyle')) return;
    var st = document.createElement('style');
    st.id = 'nusPoolStyle';
    st.textContent = [
      '.nusp-ov{position:fixed;inset:0;z-index:99970;background:rgba(4,6,12,.8);backdrop-filter:blur(6px);display:flex;align-items:center;justify-content:center;padding:16px;font-family:"Segoe UI",Inter,system-ui,sans-serif;color:#eef0f6;text-align:left}',
      '.nusp{width:min(920px,100%);max-height:92vh;overflow:auto;background:#12141b;border:1px solid rgba(255,255,255,.12);border-radius:16px;padding:18px;box-shadow:0 30px 90px -20px #000;line-height:1.45}',
      '.nusp h2{font-size:17px;margin:0;font-weight:700}',
      '.nusp .sub{color:#8e94a7;font-size:12px;line-height:1.55;margin:4px 0 12px}',
      '.nusp .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:8px;margin-bottom:10px}',
      '.nusp label{display:block;font-size:11px;color:#8e94a7;margin-bottom:3px}',
      '.nusp input,.nusp select,.nusp textarea{width:100%;box-sizing:border-box;background:rgba(255,255,255,.05);border:1px solid rgba(255,255,255,.12);border-radius:8px;padding:7px 9px;color:#eef0f6;font:inherit;font-size:12.5px;outline:none}',
      '.nusp textarea{min-height:64px;resize:vertical;font-family:ui-monospace,Consolas,monospace;font-size:11px}',
      '.nusp input:focus,.nusp select:focus,.nusp textarea:focus{border-color:#7c5cff}',
      '.nusp option{background:#171a23}',
      '.nusp button{cursor:pointer;font:inherit;font-size:12px;font-weight:600;border-radius:8px;padding:7px 11px;border:1px solid rgba(255,255,255,.16);background:rgba(255,255,255,.06);color:#eef0f6}',
      '.nusp button:hover{background:rgba(255,255,255,.12)}',
      '.nusp button.pri{background:linear-gradient(135deg,#7c5cff,#ff4d8d);border-color:transparent}',
      '.nusp button.dgr{color:#fca5a5;border-color:rgba(248,113,113,.35)}',
      '.nusp button.sm{padding:4px 8px;font-size:11px;border-radius:6px}',
      '.nusp .bar{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-bottom:12px}',
      '.nusp .sec{border-top:1px solid rgba(255,255,255,.08);margin-top:14px;padding-top:12px}',
      '.nusp .sec h3{font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:#8e94a7;margin:0 0 8px}',
      '.nusp .acc{border:1px solid rgba(255,255,255,.09);border-radius:10px;padding:9px 10px;margin-bottom:7px;background:rgba(255,255,255,.025)}',
      '.nusp .acc .top{display:flex;gap:8px;align-items:center;flex-wrap:wrap}',
      '.nusp .acc .nm{font-weight:700;font-size:12.5px}',
      '.nusp .acc .id{color:#8e94a7;font-size:11px;font-family:ui-monospace,Consolas,monospace}',
      '.nusp .acc .meta{color:#8e94a7;font-size:11px;margin:4px 0 6px;line-height:1.5}',
      '.nusp .pill{font-size:10.5px;font-weight:700;padding:2px 8px;border-radius:99px;border:1px solid rgba(255,255,255,.16);background:rgba(255,255,255,.06);color:#c7cbd8}',
      '.nusp .pill.active{color:#34d399;border-color:rgba(52,211,153,.4)}',
      '.nusp .pill.cooldown{color:#fbbf24;border-color:rgba(251,191,36,.4)}',
      '.nusp .pill.disabled{color:#9ca3af}',
      '.nusp .pill.error{color:#f87171;border-color:rgba(248,113,113,.4)}',
      '.nusp .msg{min-height:18px;font-size:12px;margin:8px 0 0;color:#8e94a7}',
      '.nusp .msg.ok{color:#6ee7b7}',
      '.nusp .msg.err{color:#fca5a5}',
      '.nusp .hd{display:flex;align-items:center;gap:8px;margin-bottom:4px}',
      '.nusp .hd .sp{flex:1}',
      '@media(max-width:640px){.nusp{padding:13px;border-radius:12px}.nusp .grid{grid-template-columns:1fr 1fr}}'
    ].join('\n');
    (document.head || document.documentElement).appendChild(st);
  }

  function poolHtml(v) {
    v = v || { accounts: [] };
    var accs = Array.isArray(v.accounts) ? v.accounts : [];
    var strats = Array.isArray(v.strategies) && v.strategies.length ? v.strategies : ['round-robin', 'least-used', 'auto-fallback'];
    var stratOpts = strats.map(function (s) {
      return '<option value="' + esc(s) + '"' + (v.strategy === s ? ' selected' : '') + '>' + esc(s) + '</option>';
    }).join('');
    var h = '<div class="hd"><h2>🧩 Muse AI Pool · Multi-Akun</h2><span class="sp"></span>' +
      '<button data-pa="refresh" class="sm" type="button">↻ Muat ulang</button>' +
      '<button data-pa="close" class="sm" type="button">✕ Tutup</button></div>' +
      '<div class="sub">Pool akun Muse berbasis <b>session cookie / auth token</b> (bukan API key resmi). Request Muse pada combo otomatis dirotasi sesuai strategi; akun yang kena limit (429/401/402/403) diistirahatkan sementara lalu router mencoba akun aktif lain secara otomatis. Konteks percakapan dipertahankan lewat header <code>x-mmuse-session</code>.</div>' +
      '<div class="bar"><span class="pill active">aktif ' + (v.active || 0) + '</span><span class="pill cooldown">cooldown ' + (v.cooling || 0) + '</span>' +
      '<span class="pill disabled">nonaktif ' + (v.disabled || 0) + '</span><span class="pill">total ' + (v.total || 0) + '</span>' +
      '<span class="pill">strategi: ' + esc(v.strategy || '-') + '</span><span class="pill">' + esc(v.file || '') + '</span></div>';

    h += '<div class="sec"><h3>Konfigurasi Pool</h3><div class="grid">' +
      '<div><label>Strategi rotasi</label><select id="nuspStrategy">' + stratOpts + '</select></div>' +
      '<div><label>Model bawaan</label><input id="nuspModel" value="' + esc(v.defaultModel || '') + '" placeholder="muse-spark-1.3"></div>' +
      '<div><label>Cooldown bawaan (detik)</label><input id="nuspCd" type="number" min="5" max="86400" value="' + esc(v.defaultCooldownSec || 60) + '"></div>' +
      '<div><label>Base URL upstream (opsional)</label><input id="nuspBase" value="' + esc(v.baseUrl || '') + '" placeholder="https://api.meta.ai/v1"></div>' +
      '</div><button class="pri" data-pa="save-conf" type="button">💾 Simpan konfigurasi</button> ' +
      '<button data-pa="reset-all" class="sm" type="button" title="Kosongkan cooldown semua akun">⏱ Reset semua cooldown</button></div>';

    h += '<div class="sec"><h3>Akun (' + accs.length + ')</h3>';
    if (!accs.length) h += '<div class="sub" style="margin:0">Belum ada akun. Tambahkan session cookie atau auth token Muse di bawah.</div>';
    for (var i = 0; i < accs.length; i++) {
      var a = accs[i] || {};
      var st = String(a.status || 'active');
      var meta = 'token terpakai: <b>' + (a.tokenUsed || 0) + '</b> · req ' + (a.requests || 0) + ' · sukses ' + (a.successes || 0) + ' · gagal ' + (a.failures || 0) +
        (a.sessionCookieMasked ? ' · cookie ' + esc(a.sessionCookieMasked) : '') + (a.authTokenMasked ? ' · token ' + esc(a.authTokenMasked) : '') +
        (st === 'cooldown' && a.cooldownRemainingSec ? ' · <b style="color:#fbbf24">cooldown ' + esc(a.cooldownRemainingSec) + ' dtk</b>' : '') +
        (a.lastError ? '<br>error terakhir: ' + esc(String(a.lastError).slice(0, 160)) : '');
      var idAttr = esc(a.id || '');
      h += '<div class="acc"><div class="top"><span class="nm">' + esc(a.label || a.id) + '</span><span class="id">' + idAttr + '</span>' +
        '<span class="pill ' + esc(st) + '">' + esc(st) + '</span><span style="flex:1"></span>' +
        '<button class="sm" type="button" data-pa="toggle" data-id="' + idAttr + '">' + (st === 'disabled' ? '▶ Aktifkan' : '⏸ Nonaktifkan') + '</button>' +
        '<button class="sm" type="button" data-pa="reset" data-id="' + idAttr + '">↺ Reset</button>' +
        '<button class="sm dgr" type="button" data-pa="del" data-id="' + idAttr + '">✕ Hapus</button></div><div class="meta">' + meta + '</div></div>';
    }
    h += '</div>';

    h += '<div class="sec"><h3>Tambah Akun</h3><div class="grid">' +
      '<div><label>Label</label><input id="nuspLabel" placeholder="Akun Utama" autocomplete="off"></div>' +
      '<div><label>ID (opsional)</label><input id="nuspId" placeholder="otomatis" autocomplete="off"></div></div>' +
      '<div class="grid" style="grid-template-columns:1fr 1fr">' +
      '<div><label>Session cookie (cookie sesi Muse/bridge)</label><textarea id="nuspCookie" placeholder="mis. session=...; __Secure-..."></textarea></div>' +
      '<div><label>Auth token (alternatif cookie)</label><textarea id="nuspToken" placeholder="token sesi Muse (tanpa / dengan Bearer)"></textarea></div></div>' +
      '<button class="pri" data-pa="add" type="button">＋ Tambah akun</button></div>';

    h += '<div class="sec"><h3>Berbagi Pool (Ekspor / Impor)</h3>' +
      '<div class="bar"><button data-pa="export" class="sm" type="button">⤓ Ekspor JSON (dengan rahasia)</button>' +
      '<button data-pa="copy" class="sm" type="button">⧉ Salin</button></div>' +
      '<textarea id="nuspShare" style="min-height:88px" placeholder="JSON share pool muncul di sini setelah Ekspor, atau tempel JSON dari perangkat lain lalu klik Impor.">' + esc(pool.shareText || '') + '</textarea>' +
      '<div style="margin-top:8px"><button class="pri" data-pa="import" type="button">⤒ Impor JSON (gabung)</button> ' +
      '<span class="sub" style="display:inline">Akun dengan id sama akan diperbarui (gabung, bukan replace).</span></div></div>';

    h += '<div class="msg ' + esc(pool.msgKind || '') + '" id="nuspMsg">' + esc(pool.msg || '') + '</div>';
    return h;
  }

  function poolRender() {
    var ov = document.getElementById('nuspOv'); if (!ov) return;
    var box = ov.querySelector('.nusp'); if (!box) return;
    var sc = box.scrollTop;
    box.innerHTML = poolHtml(pool.view);
    box.scrollTop = sc;
  }

  function poolInput(id) { var e = document.getElementById(id); return e ? String(e.value || '') : ''; }

  function poolAct(pa, el) {
    var id = el && el.getAttribute ? (el.getAttribute('data-id') || '') : '';
    var p;
    if (pa === 'close') { poolClose(); return; }
    if (pa === 'refresh') {
      p = poolApi('', 'GET').then(function (v) { pool.view = v; poolSay('Data pool dimuat ulang.', 'ok'); poolRender(); });
    } else if (pa === 'save-conf') {
      var body = {
        strategy: poolInput('nuspStrategy'),
        defaultModel: poolInput('nuspModel').trim(),
        defaultCooldownSec: +poolInput('nuspCd') || 60,
        baseUrl: poolInput('nuspBase').trim()
      };
      p = poolApi('', 'POST', body).then(function (v) { pool.view = v; poolSay('Konfigurasi pool disimpan (strategi ' + v.strategy + ').', 'ok'); poolRender(); });
    } else if (pa === 'reset-all') {
      p = poolApi('/reset-all', 'POST', {}).then(function (v) { pool.view = v; poolSay('Semua akun direset: cooldown dikosongkan dan status kembali aktif.', 'ok'); poolRender(); });
    } else if (pa === 'reset') {
      p = poolApi('/' + encodeURIComponent(id) + '/reset', 'POST', {}).then(function (v) { pool.view = v; poolSay('Akun ' + id + ' direset ke aktif.', 'ok'); poolRender(); });
    } else if (pa === 'toggle') {
      p = poolApi('/' + encodeURIComponent(id) + '/toggle', 'POST', {}).then(function (v) { pool.view = v; poolSay('Status akun ' + id + ' diubah.', 'ok'); poolRender(); });
    } else if (pa === 'del') {
      if (!window.confirm('Hapus akun "' + id + '" dari pool Muse?')) return;
      p = poolApi('/' + encodeURIComponent(id), 'DELETE').then(function (v) { pool.view = v; poolSay('Akun ' + id + ' dihapus dari pool.', 'ok'); poolRender(); });
    } else if (pa === 'add') {
      var account = { label: poolInput('nuspLabel').trim(), sessionCookie: poolInput('nuspCookie').trim(), authToken: poolInput('nuspToken').trim() };
      var cid = poolInput('nuspId').trim();
      if (cid) account.id = cid;
      p = poolApi('', 'POST', { action: 'add', account: account }).then(function (v) {
        pool.view = v;
        poolSay('Akun ditambahkan: ' + ((v.account && (v.account.label || v.account.id)) || 'ok') + ' (total ' + (v.total || 0) + ').', 'ok');
        poolRender();
      });
    } else if (pa === 'export') {
      p = poolApi('/export', 'POST', { includeSecrets: true }).then(function (r) {
        pool.shareText = JSON.stringify(r.share !== undefined ? r.share : r, null, 2);
        poolSay('Pool diekspor — salin JSON di bawah untuk dipakai di perangkat lain (berisi rahasia cookie/token!).', 'ok');
        poolRender();
      });
    } else if (pa === 'copy') {
      var t = poolInput('nuspShare');
      if (!t) { poolSay('Belum ada JSON untuk disalin — klik Ekspor dulu.', 'err'); poolRender(); return; }
      var done = function (ok) { pool.shareText = t; poolSay(ok ? 'JSON pool disalin ke clipboard.' : 'Clipboard diblokir browser — salin manual dari kotak teks.', ok ? 'ok' : 'err'); poolRender(); };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(t).then(function () { done(true); }).catch(function () {
          var ta = document.getElementById('nuspShare'); var ok = false;
          try { if (ta) { ta.focus(); ta.select(); ok = document.execCommand('copy'); } } catch (e) { ok = false; }
          done(ok);
        });
      } else {
        var ok2 = false; try { var ta2 = document.getElementById('nuspShare'); if (ta2) { ta2.focus(); ta2.select(); ok2 = document.execCommand('copy'); } } catch (e) { ok2 = false; }
        done(ok2);
      }
      return;
    } else if (pa === 'import') {
      var raw = poolInput('nuspShare').trim();
      if (!raw) { poolSay('Tempel JSON share terlebih dahulu di kotak teks.', 'err'); poolRender(); return; }
      var payload;
      try { payload = JSON.parse(raw); } catch (e) { poolSay('JSON tidak valid: ' + e.message, 'err'); poolRender(); return; }
      p = poolApi('/import', 'POST', { payload: payload, replace: false }).then(function (v) {
        pool.view = v; pool.shareText = '';
        var res = v.result || {};
        poolSay('Impor selesai: ' + (res.added || 0) + ' ditambah, ' + (res.updated || 0) + ' diperbarui, ' + (res.skipped || 0) + ' dilewati.', 'ok');
        poolRender();
      });
    } else {
      return;
    }
    if (p && p.catch) {
      p.catch(function (e) { poolSay('Gagal: ' + (e && e.message ? e.message : String(e)), 'err'); poolRender(); });
    }
  }

  function ensurePoolModal() {
    var ov = document.getElementById('nuspOv');
    if (ov) return ov;
    injectPoolStyle();
    ov = document.createElement('div');
    ov.id = 'nuspOv'; ov.className = 'nusp-ov';
    ov.innerHTML = '<div class="nusp" role="dialog" aria-modal="true" aria-label="Muse AI Pool"></div>';
    ov.addEventListener('click', function (ev) {
      if (ev.target === ov) { poolClose(); return; }
      var b = ev.target.closest && ev.target.closest('[data-pa]');
      if (b) { ev.preventDefault(); poolAct(b.getAttribute('data-pa'), b); }
    });
    document.body.appendChild(ov);
    if (!pool.bound) {
      pool.bound = true;
      window.addEventListener('keydown', function (ev) {
        if (ev.key === 'Escape' && document.getElementById('nuspOv') && !document.getElementById('nusAlightOverlay')) poolClose();
      });
    }
    return ov;
  }

  function openMusePool() {
    var ov = ensurePoolModal();
    poolSay('', '');
    pool.shareText = '';
    ov.querySelector('.nusp').innerHTML = '<div class="sub" style="margin:8px 0">Memuat pool Muse…</div>';
    poolApi('', 'GET').then(function (v) { pool.view = v; poolRender(); })
      .catch(function (e) { poolSay('Gagal memuat pool: ' + (e && e.message ? e.message : String(e)), 'err'); poolRender(); });
    return ov;
  }

  function poolClose() { var ov = document.getElementById('nuspOv'); if (ov) ov.remove(); }

  window.NUSMusePool = {
    __bridge: true,
    open: openMusePool,
    close: poolClose,
    isOpen: function () { return !!document.getElementById('nuspOv'); }
  };
})();
