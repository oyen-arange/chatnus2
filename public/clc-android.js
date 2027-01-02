/*
 * ChatNUS - CatsLoveCut Android helper (penambah kecil untuk UI 2.1.3).
 * Tugas: jika APK belum ada, arahkan ke halaman unduh GitHub; setelah terpasang,
 * otomatis membuka aplikasi. Tidak mengubah markup/Payload UI asli.
 */
(function () {
  'use strict';
  var APK_FALLBACK_URL = 'https://github.com/oyen-arange/chatnus2/releases/download/catslovecut-apk/CatsLoveCut-Android.apk';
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
  function setDownloadHint(url) {
    var el = statusEl();
    if (!el || !/^https?:\/\//i.test(String(url || ''))) return;
    if (el.querySelector('a[data-clc-dl]')) return;
    var a = document.createElement('a');
    a.setAttribute('data-clc-dl', '1');
    a.href = url; a.target = '_blank'; a.rel = 'noopener noreferrer';
    a.textContent = 'Buka halaman unduh APK';
    a.style.color = '#60a5fa'; a.style.textDecoration = 'underline'; a.style.marginLeft = '6px';
    try { el.appendChild(document.createTextNode(' ')); el.appendChild(a); } catch (e) {}
  }
  function setBtn(btn, text, disabled) {
    if (!btn) return;
    if (typeof disabled === 'boolean') btn.disabled = disabled;
    if (text != null) btn.textContent = text;
  }

  var watchTimer = null;
  function stopWatch() { if (watchTimer) { clearInterval(watchTimer); watchTimer = null; } }

  function openDownload(url) {
    try { var w = window.open(url, '_blank', 'noopener'); if (!w) setDownloadHint(url); }
    catch (e) { setDownloadHint(url); }
    setDownloadHint(url);
  }

  async function launchFlow(btn) {
    stopWatch();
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

    if (r.ok && j && j.ok && j.stage === 'installer') {
      setStatus(j.message || 'Installer APK dibuka. Selesaikan pemasangan; aplikasi akan terbuka otomatis.', false);
      setBtn(btn, 'Menunggu pemasangan...', true);
      startWatch(btn);
      return;
    }

    // Semua respons sukses lainnya = aplikasi dibuka (Windows/macOS/Linux:
    // {ok:true, platform, pid, exe} tanpa field stage; Android: stage 'opened'/'installed').
    if (r.ok && j && j.ok) {
      if (j.stage === 'installed') {
        setStatus(j.message || 'CatsLoveCut sudah terpasang. Tekan tombol untuk membuka.', false);
        setBtn(btn, 'Buka CatsLoveCut', false);
        return;
      }
      var where = j.platform === 'android' ? 'di perangkat Android'
        : (/Android|iPhone|iPad|iPod|Mobile/i.test(navigator.userAgent || '') ? 'di komputer/server ChatNUS' : 'di jendela aplikasi');
      setStatus(j.message || ('CatsLoveCut dibuka ' + where + '.'));
      setBtn(btn, 'Buka lagi', false);
      return;
    }

    var downloadUrl = (j && j.downloadUrl) || (j && j.code === 'apk-missing' ? APK_FALLBACK_URL : '');
    if (downloadUrl) {
      setStatus((j && j.error ? j.error : 'APK CatsLoveCut belum ada di perangkat.') + ' Unduh dari GitHub, lalu pasang.', false);
      openDownload(downloadUrl);
      setBtn(btn, 'Menunggu unduh & pasang...', true);
      startWatch(btn);
      return;
    }

    setStatus((j && j.error) || ('Gagal membuka (HTTP ' + r.status + ')'), true);
    setBtn(btn, 'Buka CatsLoveCut', false);
  }

  function startWatch(btn) {
    stopWatch();
    var tries = 0;
    watchTimer = setInterval(async function () {
      tries++;
      if (tries > WATCH_TRIES) {
        stopWatch();
        setStatus('Menunggu terlalu lama. Setelah APK selesai diunduh & dipasang, tekan tombol ini lagi.', true);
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
        setStatus('CatsLoveCut terpasang. Membuka...');
        launchFlow(btn);
      }
    }, WATCH_MS);
  }

  async function onLaunch(btn) {
    var clientAndroid = /Android/i.test(navigator.userAgent || '');
    // Klien HP Android tetapi server ChatNUS bukan di Android (mis. server di PC):
    // server tidak bisa memasang/membuka aplikasi di HP ini, jadi arahkan ke APK GitHub.
    if (clientAndroid) {
      var st = null;
      try {
        var rr = await fetch('/api/catslovecut/status', { headers: authHeaders() });
        st = await rr.json().catch(function () { return {}; });
      } catch (e) { st = null; }
      if (st && st.android) return launchFlow(btn);

      stopWatch();
      var url = (st && st.downloadUrl) || APK_FALLBACK_URL;
      setStatus('ChatNUS berjalan di komputer, bukan di HP ini. Unduh CatsLoveCut APK, pasang, lalu buka dari HP.', false);
      openDownload(url);
      setBtn(btn, 'Unduh / buka APK', false);
      return;
    }
    return launchFlow(btn);
  }

  // Timpa handler asli setelah skrip payload selesai mendefinisikannya.
  window.clcLaunch = onLaunch;

  // Jika halaman dibuka di Android dan status sudah bilang butuh unduh, jangan otomatis
  // (popup tanpa klik bisa diblokir); cukup pastikan tombol memakai handler baru.
})();
