/*
 * ChatNUS - CatsLoveCut Android helper (penambah kecil untuk UI 2.1.3).
 * - Merapikan kartu CatsLoveCut di layar kecil (teks di atas, tombol di bawah).
 * - Jika APK belum ada: tampilkan tombol Unduh (GitHub atau APK server/LAN).
 * - Setelah terpasang di Android/Termux: pantau lalu buka otomatis.
 * Tidak mengubah markup/payload UI asli; semua perubahan via CSS + elemen tambahan.
 */
(function () {
  'use strict';
  var APK_GITHUB_URL = 'https://github.com/oyen-arange/chatnus2/releases/download/catslovecut-apk/CatsLoveCut-0.1.1-android8-universal.apk';
  // APK CatsLoveCut 0.1.1 hasil build resmi repo: applicationId com.catslovecut.editor,
  // minSdk 26 (Android 8.0), arm64, ±31 MB, ditandatangani debug-key.
  var APK_NOTE = 'APK CatsLoveCut 0.1.1 untuk Android 8.0+ (arm64 & 32-bit). Jika gagal memasang, baca peringatan di bawah dan pastikan unduhan selesai.';

  function deviceHint(d) {
    if (!d) return '';
    var abis = d.abilist && d.abilist.length ? d.abilist : (d.abi ? [d.abi] : []);
    var has64 = abis.indexOf('arm64-v8a') >= 0;
    var has32 = abis.indexOf('armeabi-v7a') >= 0 || abis.indexOf('armeabi') >= 0;
    var h = [];
    if (!has64 && has32) h.push('HP ini sistem 32-bit (armeabi-v7a): pakai APK universal ini.');
    if (d.sdk && d.sdk < 26) h.push('Android ' + (d.android || d.sdk) + ' (API ' + d.sdk + ') lebih lama dari Android 8.0, jadi APK ini belum tentu bisa dipasang.');
    if (typeof d.dataFreeMB === 'number' && d.dataFreeMB < 400) h.push('Ruang kosong hanya ±' + d.dataFreeMB + ' MB; kosongkan minimal 500 MB sebelum memasang.');
    if (has64 === false && !has32 && abis.length) h.push('Arsitektur HP: ' + abis.join(', ') + ' (APK ini untuk ARM).');
    return h.join(' ');
  }
  var WATCH_MS = 3000;
  var WATCH_TRIES = 400; // ±20 menit

  function authHeaders() {
    try { if (typeof authH === 'function') { var h = authH() || {}; if (h.Authorization) return h; } } catch (e) {}
    try { if (typeof cn === 'function') { var c = (cn().srv || {}); if (c && c.tok) return { Authorization: 'Bearer ' + c.tok }; } } catch (e) {}
    try { if (window.__NUS_BOOT && window.__NUS_BOOT.token) return { Authorization: 'Bearer ' + window.__NUS_BOOT.token }; } catch (e) {}
    return {};
  }

  function statusEl() { return document.getElementById('clc-status'); }
  function setStatus(text, bad) {
    var el = statusEl();
    if (!el) return;
    el.textContent = text || '';
    el.style.color = bad ? '#f87171' : '';
  }
  function setBtn(btn, text, disabled) {
    if (!btn) return;
    if (typeof disabled === 'boolean') btn.disabled = disabled;
    if (text != null) btn.textContent = text;
  }

  /* ---------- CSS layout mobile ---------- */
  var CSS = [
    '.clc-dl{display:none;align-items:center;justify-content:center;gap:6px;',
    'background:rgba(59,130,246,.16);border:1px solid rgba(96,165,250,.55);color:#bfdbfe;',
    'text-decoration:none;font-weight:600;cursor:pointer;}',
    '.clc-dl:hover{background:rgba(59,130,246,.28);}',
    '.clc-note{display:block;font-size:10.5px;line-height:1.45;color:#fbbf24;margin-top:6px;}',
    '@media (max-width:720px){',
    '  .clc-card{flex-direction:column !important;align-items:stretch !important;gap:10px !important;padding:14px !important;}',
    '  .clc-card>img{display:none !important;}',
    '  .clc-body{width:100% !important;min-width:0 !important;flex:1 1 auto !important;}',
    '  .clc-actions{width:100% !important;flex-direction:column !important;align-items:stretch !important;gap:8px !important;}',
    '  .clc-actions>#clc-open-btn,.clc-actions>.clc-dl{width:100% !important;box-sizing:border-box;min-height:46px;',
    '    display:flex;align-items:center;justify-content:center;text-align:center;white-space:normal;',
    '    line-height:1.25;padding:10px 14px;border-radius:14px;font-size:13.5px;}',
    '  #clc-status{white-space:normal !important;overflow-wrap:anywhere;word-break:break-word;line-height:1.5;}',
    '  .clc-note{font-size:11px;}',
    '}'
  ].join('\n');

  function injectCss() {
    if (document.getElementById('clc-android-css')) return;
    var st = document.createElement('style');
    st.id = 'clc-android-css';
    st.textContent = CSS;
    (document.head || document.documentElement).appendChild(st);
  }

  function ensureDlBtn(actions) {
    if (!actions) return null;
    var a = document.getElementById('clc-dl-btn');
    if (a) return a;
    a = document.createElement('a');
    a.id = 'clc-dl-btn';
    a.className = 'clc-dl';
    a.rel = 'noopener noreferrer';
    a.target = '_blank';
    a.textContent = 'Unduh APK CatsLoveCut';
    actions.appendChild(a);
    return a;
  }
  function showDownload(url, note) {
    var a = document.getElementById('clc-dl-btn');
    if (a && /^https?:\/\//i.test(String(url || ''))) { a.href = url; a.style.display = 'flex'; }
    var body = document.querySelector('.clc-body');
    var noteEl = document.getElementById('clc-note');
    if (!noteEl && body) {
      noteEl = document.createElement('span');
      noteEl.id = 'clc-note';
      noteEl.className = 'clc-note';
      body.appendChild(noteEl);
    }
    if (noteEl) noteEl.textContent = note || '';
  }
  function hideDownload() {
    var a = document.getElementById('clc-dl-btn');
    if (a) a.style.display = 'none';
    var n = document.getElementById('clc-note');
    if (n) n.textContent = '';
  }

  function tagCard() {
    try {
      var btn = document.getElementById('clc-open-btn');
      if (!btn || !btn.parentElement) return;
      var actions = btn.parentElement;
      if (actions.classList && !actions.classList.contains('clc-actions')) actions.classList.add('clc-actions');
      var card = null;
      if (typeof btn.closest === 'function') card = btn.closest('.clc-card') || btn.closest('.flex.gap-3');
      if (!card) {
        var n = btn.parentElement;
        for (var i = 0; i < 6 && n; i++) {
          if (n.classList && n.classList.contains('gap-3')) { card = n; break; }
          n = n.parentElement;
        }
      }
      if (card && card.classList && !card.classList.contains('clc-card')) {
        card.classList.add('clc-card');
        var body = typeof card.querySelector === 'function' ? card.querySelector('.min-w-0.flex-1') : null;
        if (body && body.classList) body.classList.add('clc-body');
      }
      ensureDlBtn(actions);
    } catch (e) { /* DOM belum siap: abaikan, observer akan mencoba lagi */ }
  }

  injectCss();
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', tagCard);
  else tagCard();
  try {
    var queued = false;
    var mo = new MutationObserver(function () {
      if (queued) return;
      queued = true;
      setTimeout(function () { queued = false; tagCard(); }, 60);
    });
    mo.observe(document.documentElement, { childList: true, subtree: true });
  } catch (e) { setInterval(tagCard, 1500); }

  /* ---------- Logika launch ---------- */
  var watchTimer = null;
  var knownPkg = null;
  function stopWatch() { if (watchTimer) { clearInterval(watchTimer); watchTimer = null; } }

  // Launcher activity masing-masing paket (activity class bisa berbeda dari applicationId).
  var PKG_COMPONENT = {
    'com.catslovecut.editor': 'com.catslovecut.editor/com.catslovecut.editor.MainActivity',
    'app.schnitt': 'app.schnitt/app.absentmotion.MainActivity',
    'app.absentmotion': 'app.absentmotion/app.absentmotion.MainActivity'
  };
  function intentUri(pkg) {
    var comp = PKG_COMPONENT[pkg] || (pkg + '/' + pkg + '.MainActivity');
    return 'intent://launch/#Intent;action=android.intent.action.MAIN;category=android.intent.category.LAUNCHER;component=' + comp + ';end';
  }
  function fireIntent(pkg) {
    try { window.location.href = intentUri(pkg); return true; } catch (e) { return false; }
  }
  // Buka aplikasi Android lewat intent dari klik pengguna (tidak dibatasi BAL seperti am dari Termux background).
  function openInstalledAndroid(btn, pkg) {
    knownPkg = pkg || knownPkg || 'com.catslovecut.editor';
    setBtn(btn, 'Membuka...', true);
    setStatus('Membuka CatsLoveCut...');
    var becameHidden = false;
    var onVis = function () { if (document.visibilityState === 'hidden') becameHidden = true; };
    document.addEventListener('visibilitychange', onVis);
    fireIntent(knownPkg);
    setTimeout(function () {
      document.removeEventListener('visibilitychange', onVis);
      if (becameHidden) { setStatus('CatsLoveCut dibuka.'); setBtn(btn, 'Buka lagi', false); return; }
      // Intent tidak membuka (browser/WebView membatasi): coba jalur server (am/monkey) sebagai cadangan.
      setStatus('Jika CatsLoveCut tidak terbuka, izinkan Termux: Setelan → Aplikasi → Termux → Tampil di atas aplikasi lain, lalu ketuk Buka lagi. Atau buka langsung dari ikon aplikasi.', true);
      setBtn(btn, 'Buka CatsLoveCut', false);
      try {
        fetch('/api/catslovecut/launch', {
          method: 'POST',
          headers: Object.assign({ 'Content-Type': 'application/json' }, authHeaders()),
          body: '{}'
        }).catch(function () {});
      } catch (e) {}
    }, 2600);
  }

  function startWatch(btn) {
    stopWatch();
    var tries = 0;
    watchTimer = setInterval(async function () {
      tries++;
      if (tries > WATCH_TRIES) {
        stopWatch();
        setStatus('Menunggu terlalu lama. Setelah APK selesai diunduh & dipasang, tekan tombol Buka.', true);
        setBtn(btn, 'Buka CatsLoveCut', false);
        return;
      }
      var st;
      try {
        var rr = await fetch('/api/catslovecut/status', { headers: authHeaders() });
        st = await rr.json().catch(function () { return {}; });
      } catch (e) { return; }
      if (st && st.ok && st.installedPackage) {
        stopWatch();
        knownPkg = st.installedPackage;
        // Hasil instalasi dari Package Installer: paling andal pengguna mengetuk "Buka" di layar installer.
        // Di sini kita siapkan tombol; ketukan berikutnya memakai intent dari gestur pengguna.
        setStatus('CatsLoveCut terpasang. Ketuk tombol “Buka CatsLoveCut” di bawah (atau tombol Buka di layar instalasi).', false);
        setBtn(btn, 'Buka CatsLoveCut', false);
      }
    }, WATCH_MS);
  }

  async function launchFlow(btn) {
    stopWatch();
    hideDownload();
    setBtn(btn, 'Membuka...', true);
    setStatus('Menjalankan CatsLoveCut...');

    var r, j;
    try {
      r = await fetch('/api/catslovecut/launch', {
        method: 'POST',
        headers: Object.assign({ 'Content-Type': 'application/json' }, authHeaders()),
        body: '{}',
      });
      j = await r.json().catch(function () { return {}; });
    } catch (e) {
      setStatus('Backend ChatNUS tidak terjangkau: ' + e, true);
      setBtn(btn, 'Buka CatsLoveCut', false);
      return;
    }

    // Installer sistem terbuka (APK lokal ditemukan server): tunggu & buka otomatis.
    if (r.ok && j && j.ok && j.stage === 'installer') {
      setStatus(j.message || 'Installer APK dibuka. Selesaikan pemasangan; aplikasi akan terbuka otomatis.', false);
      setBtn(btn, 'Menunggu pemasangan...', true);
      startWatch(btn);
      return;
    }

    // Semua respons sukses lain = aplikasi dibuka (Windows {pid,exe} tanpa stage,
    // atau Android stage opened/installed).
    if (r.ok && j && j.ok) {
      if (j.stage === 'installed') {
        setStatus(j.message || 'CatsLoveCut sudah terpasang. Tekan tombol Buka jika belum terbuka.', false);
        setBtn(btn, 'Buka CatsLoveCut', false);
        return;
      }
      if (j.platform === 'android') {
        // am/monkey dari Termux bisa dibatasi di background; intent browser dari gestur tetap kita tembakkan.
        knownPkg = j.package || knownPkg || 'com.catslovecut.editor';
        fireIntent(knownPkg);
        setStatus(j.message || 'CatsLoveCut dibuka di perangkat Android. Jika tidak muncul, ketuk Buka lagi atau buka dari ikon.', false);
        setBtn(btn, 'Buka lagi', false);
        return;
      }
      var where = (/Android|iPhone|iPad|iPod|Mobile/i.test(navigator.userAgent || '')) ? 'di komputer/server ChatNUS' : 'di jendela aplikasi';
      setStatus(j.message || ('CatsLoveCut dibuka ' + where + '.'));
      setBtn(btn, 'Buka lagi', false);
      return;
    }

    // APK tidak ada di server/perangkat: tampilkan tombol unduh + pantau pemasangan (Android server).
    var url = (j && j.downloadUrl) || APK_GITHUB_URL;
    setStatus((j && j.error) || 'APK CatsLoveCut belum tersedia. Unduh lewat tombol di bawah, lalu pasang.', false);
    showDownload(url, [APK_NOTE, deviceHint(j && j.device)].filter(Boolean).join(' '));
    setBtn(btn, 'Buka CatsLoveCut', false);
    if (/Android/i.test(navigator.userAgent || '')) startWatch(btn);
  }

  // Klien HP Android tetapi server ChatNUS bukan Android (mis. server di PC):
  // server tidak bisa memasang/membuka aplikasi di HP; arahkan unduh (utamakan APK lokal server via LAN).
  async function remoteAndroidFlow(btn, st) {
    stopWatch();
    var url = (st && st.apk) ? '/catslovecut.apk' : ((st && st.downloadUrl) || APK_GITHUB_URL);
    var baseNote = (st && st.apk)
      ? 'APK diambil langsung dari server ChatNUS di jaringan ini (ukuran besar, unduh lewat WiFi). ' + APK_NOTE
      : APK_NOTE;
    setStatus('ChatNUS berjalan di komputer/server lain. Unduh APK lewat tombol di bawah, pasang di HP, lalu buka dari ikon aplikasi.', false);
    showDownload(url, [baseNote, deviceHint(st && st.device)].filter(Boolean).join(' '));
    setBtn(btn, 'Buka CatsLoveCut', false);
  }

  async function onLaunch(btn) {
    tagCard();
    var clientAndroid = /Android/i.test(navigator.userAgent || '');
    if (clientAndroid) {
      var st = null;
      try {
        var ctl = (typeof AbortController !== 'undefined') ? new AbortController() : null;
        var tm = ctl ? setTimeout(function () { try { ctl.abort(); } catch (e) {} }, 6000) : null;
        var rr = await fetch('/api/catslovecut/status', Object.assign({ headers: authHeaders() }, ctl ? { signal: ctl.signal } : {}));
        if (tm) clearTimeout(tm);
        st = await rr.json().catch(function () { return {}; });
      } catch (e) { st = null; }
      // Server ChatNUS berjalan di HP yang sama (Termux): jika paket sudah terdeteksi,
      // buka lewat intent dari gestur klik — jalur paling andal.
      if (st && st.android && st.installedPackage) {
        return openInstalledAndroid(btn, st.installedPackage);
      }
      if (st && st.android) return launchFlow(btn);
      // Server di komputer lain: kalau paket di HP sudah diketahui (status tidak bisa mendeteksi dari server PC),
      // pengguna tetap bisa membuka lewat intent; tetapi defaultnya arahkan unduh.
      return remoteAndroidFlow(btn, st);
    }
    return launchFlow(btn);
  }

  window.clcLaunch = onLaunch;
})();
