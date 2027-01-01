/* ChatNUS · Alight Motion editor — aplikasi utama (UI ala Alight Motion: beranda, proyek, timeline, dock tool, efek, AI) */
import {
  PRESETS, EFFECT_TYPES, ANIMS, FILTER_DEFS, BLEND_MODES,
  clamp, num, uid, isColor, evalKeyframes, layerProps,
  Renderer, createMediaForLayer, waitMediaReady, computeBitrate, findPreset,
  projectDuration, summaryForXml, buildXmlLocal
} from './renderer.js';
import { AI_SYSTEM_PROMPT, projectSummary, heuristicPlan, parseAiPlan, applyOps } from './ai.js';

/* ---------------- util ---------------- */
const $ = (s, root = document) => root.querySelector(s);
const $$ = (s, root = document) => Array.from(root.querySelectorAll(s));
const E = v => String(v == null ? '' : v).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const sleep = ms => new Promise(r => setTimeout(r, ms));
const round2 = v => Math.round(num(v) * 100) / 100;
const pad2 = n => String(n).padStart(2, '0');
const fmtTime = s => {
  s = Math.max(0, num(s));
  const m = Math.floor(s / 60), sec = Math.floor(s % 60), d = Math.floor((s * 10) % 10);
  return pad2(m) + ':' + pad2(sec) + '.' + d;
};
const fmtTc = (s, fps) => {
  s = Math.max(0, num(s)); fps = Math.max(1, Math.round(num(fps, 30)));
  const m = Math.floor(s / 60), sec = Math.floor(s % 60), f = Math.min(fps - 1, Math.floor((s % 1) * fps));
  return pad2(m) + ':' + pad2(sec) + ':' + pad2(f);
};
const fmtBytes = b => b >= 1048576 ? (b / 1048576).toFixed(2) + ' MB' : b >= 1024 ? (b / 1024).toFixed(1) + ' KB' : b + ' B';
const color6 = (v, d = '#ffffff') => (typeof v === 'string' && /^#[0-9a-fA-F]{6}/.test(v)) ? v.slice(0, 7) : d;
const relTime = ts => {
  const d = Math.max(0, Date.now() - num(ts, 0)), m = Math.floor(d / 60000);
  if (m < 1) return 'baru saja';
  if (m < 60) return m + ' mnt lalu';
  const h = Math.floor(m / 60); if (h < 24) return h + ' jam lalu';
  const dd = Math.floor(h / 24); return dd + ' hari lalu';
};
const sIcon = l => ({ video: '🎬', image: '🖼', text: 'Ｔ', shape: '◆', audio: '🎵' }[l && l.type] || '▪');
const typeClass = l => (l && (l.type === 'text' || l.type === 'shape' || l.type === 'audio' || l.type === 'image' || l.type === 'video')) ? l.type : 'video';
const lockName = n => String(n || '').replace(/[\\/:*?"<>|]+/g, '-').replace(/\s+/g, ' ').trim().slice(0, 80) || 'alight';

let toastTimer = 0;
function toast(msg, kind = '') {
  const t = $('#toast'); if (!t) return;
  t.textContent = msg; t.className = 'show ' + kind;
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.className = kind; }, 3400);
}

/* ---------------- warna: konversi HSV / HEX / RGBA ---------------- */
function parseColor(str) {
  const s = String(str == null ? '' : str).trim();
  const m = /^#([0-9a-fA-F]{3,8})$/.exec(s);
  if (!m) return null;
  let hx = m[1];
  if (hx.length === 3 || hx.length === 4) hx = hx.split('').map(c => c + c).join('');
  if (hx.length === 6) hx += 'ff';
  if (hx.length !== 8) return null;
  return {
    r: parseInt(hx.slice(0, 2), 16), g: parseInt(hx.slice(2, 4), 16), b: parseInt(hx.slice(4, 6), 16),
    a: Math.round(parseInt(hx.slice(6, 8), 16) / 255 * 100)
  };
}
function rgbToHex(r, g, b) {
  return '#' + [r, g, b].map(v => clamp(Math.round(v), 0, 255).toString(16).padStart(2, '0')).join('');
}
function rgbToHsv(r, g, b) {
  r /= 255; g /= 255; b /= 255;
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn;
  let h = 0;
  if (d) {
    if (mx === r) h = ((g - b) / d) % 6;
    else if (mx === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
    h *= 60; if (h < 0) h += 360;
  }
  return { h, s: mx ? (d / mx) * 100 : 0, v: mx * 100 };
}
function hsvToRgb(h, s, v) {
  h = ((h % 360) + 360) % 360; s = clamp(s, 0, 100) / 100; v = clamp(v, 0, 100) / 100;
  const c = v * s, x = c * (1 - Math.abs(((h / 60) % 2) - 1)), m = v - c;
  let r = 0, g = 0, b = 0;
  if (h < 60) { r = c; g = x; } else if (h < 120) { r = x; g = c; } else if (h < 180) { g = c; b = x; }
  else if (h < 240) { g = x; b = c; } else if (h < 300) { r = x; b = c; } else { r = c; b = x; }
  return { r: Math.round((r + m) * 255), g: Math.round((g + m) * 255), b: Math.round((b + m) * 255) };
}
function colorString(rgb, alphaPct) {
  return rgbToHex(rgb.r, rgb.g, rgb.b) + (alphaPct < 100 ? Math.round(clamp(alphaPct, 0, 100) / 100 * 255).toString(16).padStart(2, '0') : '');
}

/* ---------------- ikon SVG ---------------- */
const svgI = (d, extra = '') => '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" ' + extra + '>' + d + '</svg>';
const ICONS = {
  back: svgI('<path d="M19 12H5"/><path d="m11 18-6-6 6-6"/>'),
  gear: svgI('<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/>'),
  export: svgI('<path d="M12 16V4"/><path d="m7 9 5-5 5 5"/><path d="M4 16v3a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3"/>'),
  undo: svgI('<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11"/>'),
  redo: svgI('<path d="m15 14 5-5-5-5"/><path d="M20 9H9.5a5.5 5.5 0 0 0 0 11H13"/>'),
  start: svgI('<path d="M19 20 9 12l10-8z" fill="currentColor"/><path d="M5 19V5"/>'),
  end: svgI('<path d="M5 4l10 8-10 8z" fill="currentColor"/><path d="M19 5v14"/>'),
  play: svgI('<path d="M6 4l14 8-14 8z" fill="currentColor" stroke="none"/>'),
  pause: svgI('<rect x="6" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/><rect x="14" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/>'),
  loop: svgI('<path d="m17 2 4 4-4 4"/><path d="M3 11v-1a4 4 0 0 1 4-4h14"/><path d="m7 22-4-4 4-4"/><path d="M21 13v1a4 4 0 0 1-4 4H3"/>'),
  fit: svgI('<path d="M8 3H5a2 2 0 0 0-2 2v3"/><path d="M21 8V5a2 2 0 0 0-2-2h-3"/><path d="M3 16v3a2 2 0 0 0 2 2h3"/><path d="M16 21h3a2 2 0 0 0 2-2v-3"/>'),
  plus: svgI('<path d="M12 5v14"/><path d="M5 12h14"/>'),
  shape: svgI('<rect x="3.5" y="3.5" width="17" height="17" rx="4"/>'),
  media: svgI('<rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="8.5" cy="9.5" r="1.6"/><path d="m21 15-4.5-4.5L7 20"/>'),
  audio: svgI('<path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/>'),
  obj: svgI('<path d="M12 3l1.9 4.9L19 9.8l-5.1 1.9L12 16.6l-1.9-4.9L5 9.8l5.1-1.9z"/><path d="M19 15l.8 2 2 .8-2 .8-.8 2-.8-2-2-.8 2-.8z"/>'),
  tpl: svgI('<rect x="3" y="3" width="7.5" height="7.5" rx="2"/><rect x="13.5" y="3" width="7.5" height="7.5" rx="2"/><rect x="3" y="13.5" width="7.5" height="7.5" rx="2"/><rect x="13.5" y="13.5" width="7.5" height="7.5" rx="2"/>'),
  free: svgI('<path d="M12 20h9"/><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4z"/>'),
  fx: svgI('<path d="m14.5 4.5 5 5"/><path d="M3 21 16.5 7.5l-2-2L1 19z"/><path d="M19 2v3M20.5 3.5h-3M5 3v2M6 4H4"/>'),
  color: svgI('<path d="M12 2s7 7.6 7 12a7 7 0 0 1-14 0C5 9.6 12 2 12 2z"/>'),
  border: svgI('<rect x="4" y="4" width="16" height="16" rx="3"/><path d="M8 8h8v8H8z" stroke-dasharray="2 2"/>'),
  blend: svgI('<path d="m12 2 9 5-9 5-9-5z"/><path d="m3 12 9 5 9-5"/><path d="m3 17 9 5 9-5"/>'),
  move: svgI('<path d="M12 2v20M2 12h20"/><path d="m9 5 3-3 3 3M9 19l3 3 3-3M5 9l-3 3 3 3M19 9l3 3-3 3"/>'),
  text: svgI('<path d="M4 7V5h16v2"/><path d="M12 5v14"/><path d="M9 19h6"/>'),
  anim: svgI('<path d="M12 3l9 9-9 9-9-9z"/><path d="m10 12 2 2 3.5-3.5"/>'),
  layers: svgI('<path d="M12 2 2 7l10 5 10-5z"/><path d="m2 12 10 5 10-5"/><path d="m2 17 10 5 10-5"/>'),
  eye: svgI('<path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7z"/><circle cx="12" cy="12" r="3"/>'),
  eyeOff: svgI('<path d="m3 3 18 18"/><path d="M10.6 5.2A10.9 10.9 0 0 1 12 5c6.5 0 10 7 10 7a18 18 0 0 1-3.3 4.2"/><path d="M6.3 6.3A18 18 0 0 0 2 12s3.5 7 10 7a10.9 10.9 0 0 0 4.7-1.1"/>'),
  copy: svgI('<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>'),
  trash: svgI('<path d="M3 6h18"/><path d="M8 6V4h8v2"/><path d="m6 6 1 14h10l1-14"/>'),
  close: svgI('<path d="M18 6 6 18M6 6l12 12"/>'),
  dropper: svgI('<path d="m2 22 1-5 9.5-9.5 3 3L6 20z"/><path d="m14 5 2-2a2.1 2.1 0 0 1 3 3l-2 2z"/><path d="m11 8 5 5"/>'),
  search: svgI('<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>'),
  sun: svgI('<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>')
};

/* ---------------- konfigurasi & API ---------------- */
const cfg = { tok: '', url: '' };
let base = /^https?:$/.test(location.protocol) ? location.origin : '';
function adoptCfg(url, token) {
  if (token) cfg.tok = String(token);
  if (url && /^https?:/i.test(String(url))) cfg.url = String(url);
  if (!base && cfg.url) base = cfg.url.replace(/\/+$/, '');
}
function pullBoot() {
  try { const b = window.__NUS_BOOT; if (b) adoptCfg(b.url, b.token); } catch (e) { /* ignore */ }
  try {
    if (window.parent && window.parent !== window) {
      const P = window.parent;
      if (P.NUSWS && typeof P.NUSWS.resolve === 'function') {
        const x = P.NUSWS.resolve(null);
        if (x && typeof x.then === 'function') x.then(v => v && adoptCfg(v.url, v.tok)).catch(() => {});
        else if (x) adoptCfg(x.url, x.tok);
      }
      if (P.NUSCONN && typeof P.NUSCONN.cfg === 'function') { const c = P.NUSCONN.cfg(); if (c) adoptCfg(c.url, c.tok); }
    }
  } catch (e) { /* beda origin: andalkan postMessage dari bridge */ }
  if (!base) base = (cfg.url || 'http://localhost:8787').replace(/\/+$/, '');
}

async function api(path, opts = {}) {
  const headers = Object.assign({}, opts.headers || {});
  let body = opts.body;
  if (body !== undefined && body !== null && typeof body !== 'string' && !(body instanceof FormData) && !(body instanceof Blob)) {
    headers['Content-Type'] = 'application/json'; body = JSON.stringify(body);
  }
  if (cfg.tok) headers['Authorization'] = 'Bearer ' + cfg.tok;
  let res;
  try { res = await fetch((base || '') + path, Object.assign({}, opts, { headers, body })); }
  catch (e) { throw new Error('Tidak dapat terhubung ke server ChatNUS (' + ((e && e.message) || e) + ')'); }
  const ct = res.headers.get('content-type') || '';
  let data = null;
  if (ct.includes('json')) { try { data = await res.json(); } catch (e) { data = null; } }
  else { try { data = await res.text(); } catch (e) { data = null; } }
  if (!res.ok) {
    const msg = data && typeof data === 'object' ? (data.error || data.message || ('HTTP ' + res.status)) : (String(data || '').slice(0, 180) || ('HTTP ' + res.status));
    const err = new Error(msg); err.status = res.status; err.data = data; throw err;
  }
  return data;
}

/* ---------------- state ---------------- */
function newProject() {
  return { name: 'Proyek Alight Motion', width: 1080, height: 1920, fps: 30, duration: 10, background: '#000000', layers: [], effects: [], version: 1 };
}
const S = {
  project: newProject(),
  runtime: {},
  media: [],
  sel: null,
  time: 0,
  playing: false,
  loop: true,
  renderer: null,
  raf: 0,
  lastTs: 0,
  tlDrag: null,
  tlScrub: null,
  drag: null,
  xml: null,
  result: null,
  aiBusy: false,
  rendering: false,
  audioCtx: null,
  audioDest: null,
  status: null,
  ro: null,
  resizePending: false,
  view: 'home',
  tool: null,
  addTab: 'shape',
  fxCat: 'all',
  fxQuery: '',
  colorTarget: 'fill',
  pick: { h: 0, s: 0, v: 100, a: 100 },
  history: [],
  histIdx: -1,
  histLock: false,
  recentId: null,
  npAspect: '9:16',
  npElement: 'kosong',
  npTemplate: null,
  npSize: { w: 1080, h: 1920 }
};

ensureRendererRef();
function ensureRendererRef() {
  if (!S.renderer) S.renderer = new Renderer(S.project, S.runtime);
  else { S.renderer.project = S.project; S.renderer.runtime = S.runtime; }
}
const findLayer = id => (S.project.layers || []).find(l => l && l.id === id) || null;
const selLayer = () => (S.sel ? findLayer(S.sel) : null);
const totalDur = () => projectDuration(S.project);
const layersTopFirst = () => S.project.layers.slice().reverse();
const hasLayer = t => S.project.layers.some(l => l && !l.hidden && l.type === t);

/* ---------------- undo / redo (snapshot proyek) ---------------- */
function snapshotProject() {
  const p = S.project;
  return JSON.stringify({
    name: p.name, width: p.width, height: p.height, fps: p.fps, duration: p.duration, background: p.background,
    layers: p.layers, effects: p.effects || []
  });
}
function commit(label = '') {
  if (S.histLock) return;
  try {
    const snap = snapshotProject();
    if (S.history[S.histIdx] && S.history[S.histIdx].snap === snap) return;
    S.history = S.history.slice(0, S.histIdx + 1);
    S.history.push({ snap, label, at: Date.now() });
    if (S.history.length > 40) S.history.shift();
    S.histIdx = S.history.length - 1;
    updateHistoryButtons();
  } catch (e) { /* ignore */ }
}
function updateHistoryButtons() {
  const u = $('#btnUndo'), r = $('#btnRedo');
  if (u) u.disabled = S.histIdx <= 0;
  if (r) r.disabled = S.histIdx >= S.history.length - 1;
}
function applyHistory(dir) {
  const idx = S.histIdx + dir;
  if (idx < 0 || idx >= S.history.length) { toast(dir < 0 ? 'Tidak ada yang bisa dibatalkan' : 'Tidak ada yang bisa diulang'); return; }
  S.histIdx = idx;
  const item = S.history[idx];
  try { restoreSnapshot(item.snap, { silent: true }); } catch (e) { toast('Gagal memulihkan riwayat: ' + e.message, 'err'); return; }
  updateHistoryButtons();
  toast((dir < 0 ? '↶ Dibatalkan' : '↷ Diulang') + (item.label ? ': ' + item.label : ''), 'ok');
}

/* ---------------- layer & media runtime ---------------- */
function moveLayerTo(layer, nx, ny) {
  const lt = Math.max(0, S.time - num(layer.start, 0));
  const cur = layerProps(layer, lt);
  const kx = layer.keyframes && Array.isArray(layer.keyframes.x) ? layer.keyframes.x : null;
  const ky = layer.keyframes && Array.isArray(layer.keyframes.y) ? layer.keyframes.y : null;
  if (kx && kx.length) { const d = nx - cur.x; if (d) kx.forEach(k => { k.v = round2(num(k.v) + d); }); }
  if (ky && ky.length) { const d = ny - cur.y; if (d) ky.forEach(k => { k.v = round2(num(k.v) + d); }); }
  layer.x = round2(nx); layer.y = round2(ny);
}

function attachRuntime(layer, file) {
  let rt;
  try { rt = createMediaForLayer({ type: layer.type, volume: num(layer.volume, 100) }, file); }
  catch (e) { console.warn('[alight] gagal membuat runtime media', e); return null; }
  rt.mediaId = layer.mediaId || ''; rt.ready = false;
  S.runtime[layer.id] = rt;
  waitMediaReady(rt).then(() => { rt.ready = true; refreshStageEmpty(); draw(); });
  return rt;
}
function releaseLayerRuntime(layer) {
  const rt = S.runtime[layer.id];
  if (!rt) return;
  try { if (rt.el) { rt.el.pause && rt.el.pause(); rt.el.removeAttribute && rt.el.removeAttribute('src'); rt.el.load && rt.el.load(); } } catch (e) { /* ignore */ }
  try { if (rt.url && rt.url.startsWith('blob:')) URL.revokeObjectURL(rt.url); } catch (e) { /* ignore */ }
  delete S.runtime[layer.id];
  try { if (rt.audioSrc) { rt.audioSrc.disconnect(); } } catch (e) { /* ignore */ }
}
function kindOfFile(file) {
  const t = String(file.type || '');
  if (t.startsWith('video/')) return 'video';
  if (t.startsWith('audio/')) return 'audio';
  if (t.startsWith('image/')) return 'image';
  if (/\.(mp4|m4v|mov|webm|mkv|ogv)$/i.test(file.name)) return 'video';
  if (/\.(mp3|wav|m4a|aac|ogg|oga|opus|flac)$/i.test(file.name)) return 'audio';
  if (/\.(png|jpe?g|webp|gif|bmp|avif|svg)$/i.test(file.name)) return 'image';
  return null;
}

async function importFiles(fileList) {
  const files = Array.from(fileList || []);
  if (!files.length) return;
  let added = 0, skipped = 0, loaded = 0;
  for (const file of files) {
    if (/\.json$/i.test(file.name) || String(file.type || '').indexOf('json') >= 0) {
      if (await loadProjectJson(file)) loaded++;
      continue;
    }
    const kind = kindOfFile(file);
    if (!kind) { skipped++; continue; }
    toast('Mengimpor ' + file.name + '…');
    let rt;
    try { rt = createMediaForLayer({ type: kind, volume: 100 }, file); } catch (e) { skipped++; continue; }
    await waitMediaReady(rt);
    const media = {
      id: uid('m'), name: file.name, type: kind, size: file.size || 0, file,
      url: rt.url, width: rt.width || 0, height: rt.height || 0, duration: rt.duration || 0
    };
    S.media.push(media); added++;
  }
  if (added) {
    if (added === 1 && !S.project.layers.length && !loaded) {
      const m = S.media[S.media.length - 1];
      addMediaLayer(m, 0);
      closeSheet('sheetAdd');
    } else {
      toast(added + ' media diimpor. Ketuk kartu media untuk menambahkannya ke timeline.', 'ok');
    }
  }
  if (skipped) toast(skipped + ' file dilewati (format tidak didukung).', 'err');
  refreshAll();
  if (S.sheet === 'sheetAdd') renderAddPane(S.addTab);
}

function addMediaLayer(media, atTime) {
  if (!media) return null;
  const curDur = totalDur();
  let start = clamp(num(atTime, 0), 0, Math.max(0, curDur - 0.15));
  let len = media.type === 'image' ? 4 : Math.max(0.5, round2(media.duration || 5));
  let end = round2(start + len);
  const layer = {
    id: uid(media.type), type: media.type, name: baseNameOf(media.name),
    fileName: media.name, mediaId: media.id,
    start: round2(start), end, x: 50, y: 50, scale: 100, rotation: 0, opacity: 100,
    hidden: false, blend: 'source-over', anim: '', animDur: 0.7, filter: {}, keyframes: {},
    fit: 'cover', w: 100, h: 100, speed: 1, volume: 100, trimStart: 0, flipX: false, flipY: false
  };
  S.project.layers.push(layer);
  attachRuntime(layer, media.file);
  if (end > num(S.project.duration, 0)) S.project.duration = Math.ceil(end * 10) / 10;
  S.sel = layer.id;
  commit('Tambah ' + media.type);
  refreshAll();
  toast('Layer "' + layer.name + '" ditambahkan (' + layer.start + '–' + layer.end + ' dtk)', 'ok');
  return layer;
}
function baseNameOf(n) { return String(n || 'media').replace(/\.[^.]+$/, '').slice(0, 46) || 'media'; }

function addTextLayer(opts = {}) {
  const dur = totalDur();
  const start = opts.start !== undefined ? clamp(num(opts.start, 0), 0, 36000) : clamp(S.time, 0, Math.max(0, dur - 0.5));
  const end = opts.end !== undefined ? Math.max(start + 0.2, round2(num(opts.end, start + 4))) : Math.min(Math.max(dur, start + 1), round2(start + (opts.len || 4)));
  const layer = {
    id: uid('text'), type: 'text', name: opts.name || String(opts.text || 'Teks Baru').slice(0, 22),
    text: opts.text !== undefined ? opts.text : 'Teks Baru',
    start: round2(start), end: round2(end), x: opts.x !== undefined ? opts.x : 50, y: opts.y !== undefined ? opts.y : 34,
    scale: 100, rotation: opts.rotation || 0, opacity: opts.opacity !== undefined ? opts.opacity : 100, hidden: false, blend: 'source-over',
    w: opts.w || 86, fontSize: opts.fontSize || 96, color: opts.color || '#ffffff',
    fontWeight: opts.fontWeight || '900', align: opts.align || 'center',
    fontFamily: opts.fontFamily || "'Segoe UI', Inter, system-ui, sans-serif",
    stroke: opts.stroke !== undefined ? opts.stroke : '#000000', strokeWidth: opts.strokeWidth !== undefined ? opts.strokeWidth : 6,
    textBg: opts.textBg || '', letterSpacing: opts.letterSpacing || 0,
    anim: opts.anim !== undefined ? opts.anim : '', animDur: 0.7,
    flipX: false, flipY: false, filter: {}, keyframes: {}
  };
  S.project.layers.push(layer);
  S.sel = layer.id;
  commit('Tambah teks');
  refreshAll();
  return layer;
}

const SHAPE_NAMES = { rect: 'Kotak', ellipse: 'Elips', circle: 'Lingkaran', triangle: 'Segitiga', star: 'Bintang', line: 'Garis', plus: 'Plus', ring: 'Cincin', diamond: 'Wajik', pentagon: 'Segi 5', hexagon: 'Segi 6' };
const SHAPE_IDS = ['rect', 'ellipse', 'circle', 'triangle', 'star', 'line', 'plus', 'ring', 'diamond', 'pentagon', 'hexagon'];
function addShapeLayer(kind = 'rect', opts = {}) {
  if (!SHAPE_NAMES[kind]) kind = 'rect';
  const dur = totalDur();
  const start = opts.start !== undefined ? clamp(num(opts.start, 0), 0, 36000) : clamp(S.time, 0, Math.max(0, dur - 0.5));
  const end = opts.end !== undefined ? Math.max(start + 0.2, round2(num(opts.end, start + 4))) : Math.min(Math.max(dur, start + 1), round2(start + (opts.len || 4)));
  const layer = {
    id: uid('shape'), type: 'shape', name: opts.name || SHAPE_NAMES[kind] || 'Bentuk',
    shape: kind,
    start: round2(start), end: round2(end), x: opts.x !== undefined ? opts.x : 50, y: opts.y !== undefined ? opts.y : 72,
    scale: 100, rotation: opts.rotation || 0, opacity: opts.opacity !== undefined ? opts.opacity : 100,
    hidden: false, blend: 'source-over',
    w: opts.w || (kind === 'line' ? 52 : 36), h: opts.h || (kind === 'line' ? 1 : 14), radius: opts.radius !== undefined ? opts.radius : 24,
    fill: opts.fill || (kind === 'line' ? '#ffffff' : '#ff3b6d'), stroke: opts.stroke !== undefined ? opts.stroke : '#ffffff', strokeWidth: opts.strokeWidth || 0,
    strokeCap: opts.strokeCap || 'round', strokeJoin: 'round', shadow: null, flipX: false, flipY: false,
    anim: opts.anim !== undefined ? opts.anim : '', animDur: 0.7,
    filter: {}, keyframes: {}
  };
  S.project.layers.push(layer);
  S.sel = layer.id;
  commit('Tambah bentuk');
  refreshAll();
  return layer;
}

function selectLayer(id) {
  const next = id && findLayer(id) ? id : null;
  if (S.sel !== next) {
    S.sel = next;
    if (!next) S.tool = null;
  }
  if (S.tool && next) {
    const tools = toolListFor(selLayer());
    if (!tools.includes(S.tool)) S.tool = null;
  }
  renderLayers(); renderTimeline(); renderDock();
  if (S.tool) { renderDockPanel(); showPanelHead(); } else { hidePanelHead(); const dp = $('#dockPanel'); if (dp) dp.classList.add('hidden'); }
  draw();
}

function deleteLayer(id) {
  const idx = S.project.layers.findIndex(l => l.id === id);
  if (idx < 0) return;
  const [removed] = S.project.layers.splice(idx, 1);
  releaseLayerRuntime(removed);
  if (S.sel === id) { S.sel = null; S.tool = null; hidePanelHead(); const dp = $('#dockPanel'); if (dp) dp.classList.add('hidden'); }
  commit('Hapus layer');
  refreshAll();
  toast('Layer "' + (removed.name || removed.type) + '" dihapus');
}

function duplicateLayer(id) {
  const l = findLayer(id); if (!l) return;
  const copy = JSON.parse(JSON.stringify(l));
  copy.id = uid(l.type || 'layer');
  if (copy.name) copy.name = copy.name.slice(0, 40) + ' (salinan)';
  const media = copy.mediaId ? S.media.find(m => m.id === copy.mediaId) : null;
  S.project.layers.push(copy);
  if (media) attachRuntime(copy, media.file);
  S.sel = copy.id;
  commit('Duplikat layer');
  refreshAll();
  toast('Layer diduplikat');
}

function moveLayerOrder(id, dir) {
  const arr = S.project.layers;
  const i = arr.findIndex(l => l.id === id); if (i < 0) return;
  const j = i + dir;
  if (j < 0 || j >= arr.length) return;
  const t = arr[i]; arr[i] = arr[j]; arr[j] = t;
  commit('Urutan layer');
  refreshAll();
}

/* ---------------- kanvas & pratinjau ---------------- */
function resizeStage() {
  const area = $('.stage-area'), cv = $('#stage');
  if (!area || !cv) return;
  const mobile = window.innerWidth <= 860;
  const aw = Math.max(120, area.clientWidth - 28);
  const ah = Math.max(120, Math.min(area.clientHeight - 16, mobile ? window.innerHeight * 0.5 : 1e9));
  const pa = Math.max(0.05, num(S.project.width, 1080) / Math.max(16, num(S.project.height, 1920)));
  let dw = aw, dh = dw / pa;
  if (dh > ah) { dh = ah; dw = dh * pa; }
  cv.style.width = Math.round(dw) + 'px'; cv.style.height = Math.round(dh) + 'px';
  const sc = Math.min(720 / S.project.width, 720 / S.project.height);
  const iw = Math.max(64, Math.round(S.project.width * sc)), ih = Math.max(64, Math.round(S.project.height * sc));
  if (cv.width !== iw || cv.height !== ih) { cv.width = iw; cv.height = ih; }
  draw();
}
function requestResize() {
  if (S.resizePending) return;
  S.resizePending = true;
  requestAnimationFrame(() => { S.resizePending = false; resizeStage(); });
}
function draw() {
  const cv = $('#stage'); if (!cv) return;
  ensureRendererRef();
  const ctx = cv.getContext('2d');
  try { S.renderer.draw(ctx, cv.width, cv.height, S.time, { playing: S.playing }); } catch (e) { /* jangan hentikan UI */ }
  drawSelection(ctx, cv.width, cv.height);
  const b = $('#stageBadge'); if (b) b.classList.remove('hidden');
}
function drawSelection(ctx, W, H) {
  const l = selLayer(); if (!l || l.hidden || l.type === 'audio') return;
  const s = num(l.start, 0), e = num(l.end, s + 5);
  if (S.time < s - 1e-3 || S.time > e + 1e-3) return;
  const p = layerProps(l, Math.max(0, S.time - s));
  const pw = S.project.width, ph = S.project.height;
  const k = Math.max(W / pw, H / ph), ox = (W - pw * k) / 2, oy = (H - ph * k) / 2;
  let bw, bh;
  if (l.type === 'video' || l.type === 'image') { bw = pw * num(l.w, 100) / 100; bh = ph * num(l.h, 100) / 100; }
  else if (l.type === 'shape') { bw = pw * num(l.w, 30) / 100; bh = ph * num(l.h, 14) / 100; }
  else { const lines = String(l.text || '').split(/\r?\n/).length || 1; bw = pw * num(l.w, 86) / 100; bh = num(l.fontSize, 72) * 1.25 * lines; }
  ctx.save();
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.translate(ox + pw * k * p.x / 100, oy + ph * k * p.y / 100);
  ctx.rotate(p.rotation * Math.PI / 180);
  ctx.scale(k * p.scale / 100, k * p.scale / 100);
  ctx.strokeStyle = 'rgba(255,255,255,.92)'; ctx.lineWidth = 2 / (k * p.scale / 100); ctx.setLineDash([10 / (k * p.scale / 100), 8 / (k * p.scale / 100)]);
  const r = 12 / (k * p.scale / 100);
  roundRectPath(ctx, -bw / 2, -bh / 2, bw, bh, r); ctx.stroke();
  ctx.restore();
}
function roundRectPath(ctx, x, y, w, h, r) {
  const rr = Math.max(0, Math.min(r, Math.abs(w) / 2, Math.abs(h) / 2));
  ctx.beginPath(); ctx.moveTo(x + rr, y);
  ctx.lineTo(x + w - rr, y); ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
  ctx.lineTo(x + w, y + h - rr); ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
  ctx.lineTo(x + rr, y + h); ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
  ctx.lineTo(x, y + rr); ctx.quadraticCurveTo(x, y, x + rr, y); ctx.closePath();
}
function refreshStageEmpty() {
  const ok = (S.project.layers || []).some(l => l && !l.hidden && (l.type === 'video' || l.type === 'image' || l.type === 'text' || l.type === 'shape'));
  const e = $('#stageEmpty'); if (e) e.classList.toggle('hidden', ok);
}
function updateTimeUI() {
  const total = totalDur();
  S.time = clamp(S.time, 0, total);
  const nowEl = $('#timeNow'), totEl = $('#timeTotal'), tc = $('#timecode'), tct = $('#timeTotalPill'), ph = $('#tlPlayhead');
  if (nowEl) nowEl.textContent = fmtTime(S.time);
  if (totEl) totEl.textContent = fmtTime(total);
  if (tc) tc.textContent = fmtTc(S.time, S.project.fps);
  if (tct) tct.textContent = '/' + fmtTc(total, S.project.fps);
  if (ph) ph.style.left = (clamp(S.time / Math.max(1e-6, total), 0, 1) * 100).toFixed(4) + '%';
}
function setPlayIcon() {
  const btn = $('#btnPlay'); if (btn) btn.innerHTML = S.playing ? ICONS.pause : ICONS.play;
}
function tick(ts) {
  if (!S.playing) return;
  const dt = Math.min(0.12, Math.max(0.001, (ts - S.lastTs) / 1000));
  S.lastTs = ts;
  const total = totalDur();
  S.time += dt;
  if (S.time >= total) {
    if (S.loop) S.time = S.time % total;
    else { S.time = total; pause(); updateTimeUI(); draw(); return; }
  }
  updateTimeUI(); draw();
  S.raf = requestAnimationFrame(tick);
}
function play() {
  if (S.rendering) return;
  if (S.time >= totalDur() - 0.02) S.time = 0;
  S.playing = true; S.lastTs = performance.now();
  setPlayIcon();
  cancelAnimationFrame(S.raf); S.raf = requestAnimationFrame(tick);
}
function pause() {
  S.playing = false; cancelAnimationFrame(S.raf);
  setPlayIcon();
  draw();
}
function togglePlay() { if (S.playing) pause(); else play(); }
function seek(t) {
  S.time = clamp(num(t, 0), 0, totalDur());
  updateTimeUI(); draw();
}

/* ---------------- timeline ---------------- */
function niceStep(total) {
  const steps = [0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
  for (const s of steps) if (total / s <= 9) return s;
  return 1200;
}
function renderTimeline() {
  const el = $('#timeline'), side = $('#tlSideL');
  const layers = layersTopFirst();
  if (side) {
    if (!layers.length) {
      side.innerHTML = '<div class="tl-side-head">Layer</div><div class="tl-addrow"><button class="tl-add-btn" data-open-sheet="sheetAdd" title="Tambah layer">＋</button></div>';
    } else {
      let heads = '<div class="tl-side-head">Layer · ' + layers.length + '</div><div class="tl-side-rows">';
      layers.forEach(l => {
        heads += '<div class="tl-head' + (S.sel === l.id ? ' sel' : '') + (l.hidden ? ' off' : '') + '" data-lid="' + E(l.id) + '" title="' + E(l.name || l.type) + '">' +
          '<button class="tl-eye" data-eye="1" title="' + (l.hidden ? 'Tampilkan layer' : 'Sembunyikan layer') + '">' + (l.hidden ? ICONS.eyeOff : ICONS.eye) + '</button>' +
          '<span class="tl-head-dot ' + typeClass(l) + '"></span>' +
          '<span class="tl-head-name">' + E(l.name || l.type) + '</span></div>';
      });
      heads += '</div><div class="tl-addrow"><button class="tl-add-btn" data-open-sheet="sheetAdd" title="Tambah layer">＋</button></div>';
      side.innerHTML = heads;
    }
  }
  if (!el) return;
  if (!layers.length) {
    el.innerHTML = '<div class="tl-inner" id="tlInner"><div class="tl-ruler" id="tlRuler"></div><div class="tl-playhead" id="tlPlayhead" style="left:0%"></div></div><div class="tl-empty">Belum ada layer. Ketuk ＋ untuk menambah media, teks, atau bentuk.</div>';
    return;
  }
  const total = Math.max(0.5, totalDur());
  const step = niceStep(total);
  let ticks = '';
  for (let t = 0; t <= total + 1e-6; t += step) {
    const left = (t / total) * 100;
    ticks += '<div class="tl-tick" style="left:' + left.toFixed(4) + '%">' + (step < 1 ? t.toFixed(1) : Math.round(t)) + 's</div>';
  }
  let tracks = '';
  layers.forEach(l => {
    const s = clamp(num(l.start, 0), 0, total), e = clamp(num(l.end, s + 0.2), s, total);
    const left = (s / total) * 100, w = Math.max(0.8, ((e - s) / total) * 100);
    const cls = 'tl-bar ' + typeClass(l) + (S.sel === l.id ? ' sel' : '') + (l.hidden ? ' off' : '');
    tracks += '<div class="tl-track" data-track="' + E(l.id) + '">' +
      '<div class="' + cls + '" data-lid="' + E(l.id) + '" style="left:' + left.toFixed(3) + '%;width:' + w.toFixed(3) + '%" title="' + E(l.name || l.type) + '">' +
      '<span data-h="l" style="position:absolute;left:0;top:0;bottom:0;width:8px;cursor:ew-resize"></span>' +
      '<span class="tl-bar-txt">' + sIcon(l) + ' ' + E(l.name || l.type) + '</span>' +
      '<span data-h="r" style="position:absolute;right:0;top:0;bottom:0;width:8px;cursor:ew-resize"></span>' +
      '</div></div>';
  });
  el.innerHTML = '<div class="tl-inner" id="tlInner"><div class="tl-ruler" id="tlRuler">' + ticks + '</div>' + tracks + '<div class="tl-playhead" id="tlPlayhead" style="left:0%"></div></div>';
  updateTimeUI();
}
function tlRatioToTime(clientX) {
  const inner = $('#tlInner'); if (!inner) return 0;
  const rect = inner.getBoundingClientRect();
  const r = clamp((clientX - rect.left) / Math.max(1, rect.width), 0, 1);
  return r * totalDur();
}
function timelinePointerDown(e) {
  if (S.rendering) return;
  const bar = e.target.closest && e.target.closest('.tl-bar');
  if (bar) {
    e.preventDefault(); e.stopPropagation();
    const id = bar.getAttribute('data-lid');
    const l = findLayer(id); if (!l) return;
    if (S.sel !== id) selectLayer(id);
    const handle = e.target.closest('[data-h]');
    const mode = handle ? handle.getAttribute('data-h') : 'move';
    const inner = $('#tlInner'); if (!inner) return;
    S.tlDrag = {
      id, mode, x0: e.clientX, s0: num(l.start, 0), e0: num(l.end, 1),
      rectW: Math.max(1, inner.getBoundingClientRect().width), total: totalDur(), moved: false
    };
    try { inner.setPointerCapture(e.pointerId); } catch (err) { /* ignore */ }
    return;
  }
  if (e.target.closest && (e.target.closest('.tl-ruler') || e.target.closest('.tl-track') || e.target.closest('.tl-empty'))) {
    seek(tlRatioToTime(e.clientX));
    const inner = $('#tlInner'); if (inner) { try { inner.setPointerCapture(e.pointerId); } catch (err) { /* ignore */ } }
    S.tlScrub = { target: inner || $('#timeline') };
  }
}
function timelinePointerMove(e) {
  if (S.tlScrub) { seek(tlRatioToTime(e.clientX)); return; }
  const d = S.tlDrag; if (!d) return;
  const l = findLayer(d.id); if (!l) return;
  const dt = ((e.clientX - d.x0) / d.rectW) * d.total;
  if (Math.abs(e.clientX - d.x0) > 1) d.moved = true;
  const minLen = 0.2;
  let ns = d.s0, ne = d.e0;
  if (d.mode === 'move') {
    const len = d.e0 - d.s0;
    ns = clamp(d.s0 + dt, 0, Math.max(0, d.total - len)); ne = ns + len;
  } else if (d.mode === 'l') {
    ns = clamp(d.s0 + dt, 0, d.e0 - minLen); ne = d.e0;
  } else {
    ns = d.s0; ne = clamp(d.e0 + dt, d.s0 + minLen, d.total);
  }
  l.start = round2(ns); l.end = round2(Math.max(ns + minLen, ne));
  const bar = $('#timeline .tl-bar[data-lid="' + (window.CSS && CSS.escape ? CSS.escape(d.id) : d.id) + '"]');
  if (bar) {
    bar.style.left = ((l.start / d.total) * 100).toFixed(3) + '%';
    bar.style.width = Math.max(0.8, ((l.end - l.start) / d.total) * 100).toFixed(3) + '%';
  }
  syncPropInputs({ start: l.start, end: l.end });
  draw();
}
function timelinePointerUp() {
  if (S.tlScrub) { S.tlScrub = null; }
  const d = S.tlDrag;
  if (!d) return;
  S.tlDrag = null;
  if (d.moved) { commit('Geser layer di timeline'); renderTimeline(); if (S.tool) renderDockPanel(); }
  updateTimeUI(); draw();
}
function syncPropInputs(map) {
  const root = $('#dockPanel') || document;
  for (const k of Object.keys(map)) syncSiblingInputs(root, k, round2(map[k]), null);
}

/* ---------------- interaksi kanvas (pilih & geser layer) ---------------- */
function canvasPoint(e) {
  const cv = $('#stage'), rect = cv.getBoundingClientRect();
  return { x: clamp((e.clientX - rect.left) / Math.max(1, rect.width), 0, 1) * 100, y: clamp((e.clientY - rect.top) / Math.max(1, rect.height), 0, 1) * 100 };
}
function hitLayer(px, py) {
  const pw = S.project.width, ph = S.project.height;
  const layers = S.project.layers;
  for (let i = layers.length - 1; i >= 0; i--) {
    const l = layers[i];
    if (!l || l.hidden || l.type === 'audio') continue;
    const s = num(l.start, 0), e = num(l.end, s + 5);
    if (S.time < s - 1e-3 || S.time > e + 1e-3) continue;
    const p = layerProps(l, Math.max(0, S.time - s));
    let bw, bh;
    if (l.type === 'video' || l.type === 'image') { bw = pw * num(l.w, 100) / 100 * p.scale / 100; bh = ph * num(l.h, 100) / 100 * p.scale / 100; }
    else if (l.type === 'shape') { bw = pw * num(l.w, 30) / 100 * p.scale / 100; bh = ph * num(l.h, 14) / 100 * p.scale / 100; }
    else { const lines = String(l.text || '').split(/\r?\n/).length || 1; bw = pw * num(l.w, 86) / 100 * p.scale / 100; bh = num(l.fontSize, 72) * 1.35 * lines * p.scale / 100; }
    const dx = px / 100 * pw - p.x / 100 * pw, dy = py / 100 * ph - p.y / 100 * ph;
    const a = -p.rotation * Math.PI / 180;
    const rx = dx * Math.cos(a) - dy * Math.sin(a), ry = dx * Math.sin(a) + dy * Math.cos(a);
    if (Math.abs(rx) <= bw / 2 + 1 && Math.abs(ry) <= bh / 2 + 1) return l;
  }
  return null;
}
function stagePointerDown(e) {
  if (S.rendering || S.playing) return;
  const pt = canvasPoint(e);
  const hit = hitLayer(pt.x, pt.y);
  if (!hit) { if (S.sel) selectLayer(null); return; }
  if (S.sel !== hit.id) selectLayer(hit.id);
  const p = layerProps(hit, Math.max(0, S.time - num(hit.start, 0)));
  S.drag = { id: hit.id, offX: pt.x - p.x, offY: pt.y - p.y, moved: false, x0: e.clientX, y0: e.clientY };
  try { $('#stage').setPointerCapture(e.pointerId); } catch (err) { /* ignore */ }
  const tip = $('#dragTip'); if (tip) tip.classList.remove('hidden');
  e.preventDefault();
}
function stagePointerMove(e) {
  const cv = $('#stage'); if (!cv) return;
  const pt = canvasPoint(e);
  if (S.drag) {
    const l = findLayer(S.drag.id); if (!l) return;
    if (Math.abs(e.clientX - S.drag.x0) + Math.abs(e.clientY - S.drag.y0) > 1) S.drag.moved = true;
    const nx = clamp(pt.x - S.drag.offX, -100, 200), ny = clamp(pt.y - S.drag.offY, -100, 200);
    moveLayerTo(l, nx, ny);
    syncPropInputs({ x: l.x, y: l.y });
    cv.style.cursor = 'grabbing';
    draw();
  } else {
    const hit = hitLayer(pt.x, pt.y);
    cv.style.cursor = hit ? 'grab' : 'default';
  }
}
function stagePointerUp() {
  if (!S.drag) return;
  const moved = S.drag.moved;
  S.drag = null;
  const tip = $('#dragTip'); if (tip) tip.classList.add('hidden');
  const cv = $('#stage'); if (cv) cv.style.cursor = 'grab';
  if (moved) commit('Geser layer');
  draw();
}

/* ---------------- daftar media & layer ---------------- */
function renderMedia() {
  const bin = $('#mediaBin'), hint = $('#mediaHint'), cnt = $('#mediaCount');
  if (!bin) return;
  if (cnt) cnt.textContent = String(S.media.length);
  if (hint) hint.classList.toggle('hidden', S.media.length > 0);
  bin.innerHTML = S.media.map(m => {
    let thumb;
    if (m.type === 'image') thumb = '<img src="' + E(m.url) + '" alt="">';
    else if (m.type === 'video') thumb = '<video src="' + E(m.url) + '" muted preload="metadata" playsinline></video>';
    else thumb = '<div style="display:grid;place-items:center;height:100%;font-size:26px">🎵</div>';
    return '<div class="media-card" data-mid="' + E(m.id) + '" title="' + E(m.name + ' — ketuk untuk menambah ke timeline') + '">' + thumb +
      '<span class="k">' + E(m.type) + '</span><span class="nm">' + E(m.name) + '</span></div>';
  }).join('');
}
function renderLayers() {
  const el = $('#layerList'), cnt = $('#layerCount');
  const layers = layersTopFirst();
  if (cnt) cnt.textContent = String(layers.length);
  if (!el) return;
  if (!layers.length) { el.innerHTML = '<div class="note" style="padding:4px 6px">Belum ada layer. Ketuk ＋ Tambah untuk mulai.</div>'; return; }
  el.innerHTML = layers.map(l => {
    return '<div class="layer-item' + (S.sel === l.id ? ' sel' : '') + (l.hidden ? ' off' : '') + '" data-lid="' + E(l.id) + '">' +
      '<span class="ico">' + sIcon(l) + '</span>' +
      '<span class="meta"><div class="nm">' + E(l.name || l.type) + '</div><div class="sub">' + E(l.type) + ' · ' + round2(l.start) + '–' + round2(l.end) + 's' + (l.anim ? ' · ' + E(l.anim) : '') + '</div></span>' +
      '<button class="eye" data-eye="1" title="' + (l.hidden ? 'Tampilkan layer' : 'Sembunyikan layer') + '">' + (l.hidden ? '◌' : '👁') + '</button>' +
      '</div>';
  }).join('');
}
function updateLayerLabels(l) {
  if (!l) return;
  $$('#layerList .layer-item').forEach(n => {
    if (n.getAttribute('data-lid') !== l.id) return;
    const nm = n.querySelector('.nm'); if (nm) nm.textContent = l.name || l.type;
  });
  $$('#timeline .tl-bar').forEach(bar => {
    if (bar.getAttribute('data-lid') !== l.id) return;
    const tx = bar.querySelector('.tl-bar-txt');
    if (tx) tx.textContent = sIcon(l) + ' ' + (l.name || l.type);
  });
  $$('#tlSideL .tl-head').forEach(n => {
    if (n.getAttribute('data-lid') !== l.id) return;
    const nm = n.querySelector('.tl-head-name'); if (nm) nm.textContent = l.name || l.type;
  });
}
function onMediaClick(e) {
  const card = e.target.closest && e.target.closest('[data-mid]');
  if (!card) return;
  const m = S.media.find(x => x.id === card.getAttribute('data-mid'));
  if (!m) return;
  addMediaLayer(m, S.time);
  closeSheet('sheetAdd');
  openTool(m.type === 'audio' ? 'media' : 'transform');
}
function onLayerClick(e) {
  const item = e.target.closest && e.target.closest('.layer-item');
  if (!item) return;
  const id = item.getAttribute('data-lid');
  const l = findLayer(id); if (!l) return;
  if (e.target.closest('[data-eye]')) { l.hidden = !l.hidden; commit(l.hidden ? 'Sembunyikan layer' : 'Tampilkan layer'); refreshAll(); return; }
  selectLayer(id);
  closeSheet('sheetLayers');
}

/* ---------------- sheet bawah ---------------- */
const SHEETS = ['sheetAi', 'sheetExport', 'sheetSettings', 'sheetEffects', 'sheetLayers', 'sheetAdd', 'sheetNewProject', 'sheetTutorial'];
function openSheet(id) {
  if (!id) { closeSheet(); return; }
  SHEETS.forEach(s => { const el = $('#' + s); if (el) el.classList.toggle('open', s === id); });
  S.sheet = id;
  const mm = $('#homeMenu'); if (mm) mm.classList.add('hidden');
  if (id === 'sheetSettings') renderSettings();
  if (id === 'sheetEffects') renderFx();
  if (id === 'sheetLayers') renderLayers();
  if (id === 'sheetAdd') renderAddPane(S.addTab);
  if (id === 'sheetNewProject') refreshNpUI();
  if (id === 'sheetAi') setAiStatusRefresh();
}
function closeSheet(id) {
  if (id) { const el = $('#' + id); if (el) el.classList.remove('open'); if (S.sheet === id) S.sheet = null; return; }
  SHEETS.forEach(s => { const el = $('#' + s); if (el) el.classList.remove('open'); });
  S.sheet = null;
}
function setAiStatusRefresh() { /* status AI dipertahankan saat sheet dibuka kembali */ }

function setView(v) {
  S.view = v;
  const hv = $('#homeView'), ev = $('#editorView');
  if (hv) hv.classList.toggle('hidden', v !== 'home');
  if (ev) ev.classList.toggle('hidden', v !== 'editor');
  if (v !== 'home') { renderHome(); }
  if (v === 'editor') requestResize();
}

/* ---------------- templat & elemen siap pakai ---------------- */
const G_TEXT = 'linear-gradient(135deg,#ff8a3d,#ff3b6d 55%,#7c5cff)';
const TEMPLATES = [
  { id: 'promo', name: 'Promo Kilat', desc: 'Judul + harga coret', icon: '🔥', grad: 'linear-gradient(135deg,#ff8a3d,#ff3b6d 60%,#7c5cff)', w: 1080, h: 1920, fps: 30, duration: 6,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Latar Promo', x: 50, y: 50, w: 100, h: 100, radius: 0, fill: '#ff2e63', stroke: '#ff2e63', strokeWidth: 0, opacity: 100, anim: 'fadeIn', start: 0, end: 6 },
      { kind: 'shape', shape: 'circle', name: 'Lingkaran Aksen', x: 80, y: 14, w: 40, h: 22, fill: '#ffd166', stroke: '', opacity: 92, anim: 'float', start: 0, end: 6 },
      { kind: 'text', name: 'Label', text: 'PROMO TERBATAS', x: 50, y: 30, w: 90, fontSize: 58, color: '#ffe14d', stroke: '#000000', strokeWidth: 4, fontWeight: '800', anim: 'slideDown', start: 0.1, end: 6 },
      { kind: 'text', name: 'Judul', text: 'DISKON 50%', x: 50, y: 45, w: 94, fontSize: 130, color: '#ffffff', stroke: '#000000', strokeWidth: 8, fontWeight: '900', anim: 'popIn', start: 0.3, end: 6 },
      { kind: 'text', name: 'Sub', text: 'Hanya hari ini — jangan sampai kelewatan!', x: 50, y: 56, w: 82, fontSize: 44, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '600', anim: 'slideUp', start: 0.6, end: 6 },
      { kind: 'text', name: 'CTA', text: 'BELANJA SEKARANG', x: 50, y: 78, w: 74, fontSize: 50, color: '#1a1030', stroke: '', strokeWidth: 0, fontWeight: '900', textBg: '#ffe14d', anim: 'zoomIn', start: 0.9, end: 6 }
    ] },
  { id: 'yt', name: 'Judul YouTube', desc: 'Judul + garis bawah', icon: '▶', grad: 'linear-gradient(135deg,#1a1e2e,#3c4a6e)', w: 1920, h: 1080, fps: 30, duration: 6,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Garis Bawah', x: 50, y: 60, w: 36, h: 1.6, radius: 12, fill: '#ff3b3b', stroke: '', opacity: 100, anim: 'zoomIn', start: 0.5, end: 6 },
      { kind: 'text', name: 'Judul', text: 'JUDUL VIDEO KEREN', x: 50, y: 46, w: 84, fontSize: 120, color: '#ffffff', stroke: '#000000', strokeWidth: 7, fontWeight: '900', anim: 'popIn', start: 0.1, end: 6 },
      { kind: 'text', name: 'Sub', text: 'Subjudul menarik di sini', x: 50, y: 68, w: 70, fontSize: 48, color: '#cfd6ee', stroke: '', strokeWidth: 0, fontWeight: '600', anim: 'fadeIn', start: 0.8, end: 6 }
    ] },
  { id: 'quote', name: 'Quote Estetik', desc: 'Kutipan + gradasi senja', icon: '❝', grad: 'linear-gradient(135deg,#ff9966,#ff5e62 50%,#7c5cff)', w: 1080, h: 1920, fps: 30, duration: 7,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Latar Senja', x: 50, y: 50, w: 100, h: 100, radius: 0, fill: '#2b1a55', stroke: '', opacity: 100, anim: '', start: 0, end: 7 },
      { kind: 'shape', shape: 'circle', name: 'Matahari', x: 50, y: 62, w: 86, h: 48, fill: '#ff8a5c', stroke: '', opacity: 85, anim: 'kenburns', start: 0, end: 7 },
      { kind: 'text', name: 'Tanda Kutip', text: '“', x: 24, y: 22, w: 20, fontSize: 190, color: '#ffd166', stroke: '', strokeWidth: 0, fontWeight: '900', align: 'left', anim: 'fadeIn', start: 0.2, end: 7 },
      { kind: 'text', name: 'Kutipan', text: 'Kreativitas adalah\nkecerdasan yang\nbersenang-senang.', x: 50, y: 42, w: 80, fontSize: 76, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '700', anim: 'slideUp', start: 0.4, end: 7 },
      { kind: 'text', name: 'Penulis', text: '— Albert Einstein', x: 50, y: 62, w: 70, fontSize: 40, color: '#ffd9a0', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'right', anim: 'fadeIn', start: 1, end: 7 }
    ] },
  { id: 'vlog', name: 'Vlog Harian', desc: 'Judul + tanggal', icon: '📷', grad: 'linear-gradient(135deg,#13a88a,#4b86ff 60%,#7c5cff)', w: 1080, h: 1920, fps: 30, duration: 8,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Strip Bawah', x: 50, y: 82, w: 100, h: 30, radius: 0, fill: '#0e1322', stroke: '', opacity: 78, anim: 'slideUp', start: 0.2, end: 8 },
      { kind: 'text', name: 'Judul Vlog', text: 'DAILY VLOG', x: 50, y: 76, w: 88, fontSize: 112, color: '#ffffff', stroke: '#000000', strokeWidth: 6, fontWeight: '900', align: 'left', anim: 'slideLeft', start: 0.3, end: 8 },
      { kind: 'text', name: 'Tanggal', text: 'Episode 01 · Hari ini', x: 50, y: 84, w: 88, fontSize: 44, color: '#8fe3c8', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'left', anim: 'slideLeft', start: 0.55, end: 8 }
    ] },
  { id: 'produk', name: 'Showcase Produk', desc: 'Badge + nama + CTA', icon: '🛍', grad: 'linear-gradient(135deg,#f7f7fb,#b9c4e6 55%,#4b86ff)', w: 1080, h: 1920, fps: 30, duration: 6,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Latar Produk', x: 50, y: 50, w: 100, h: 100, radius: 0, fill: '#eef1fb', stroke: '', opacity: 100, anim: '', start: 0, end: 6 },
      { kind: 'shape', shape: 'circle', name: 'Panggung', x: 50, y: 46, w: 78, h: 44, fill: '#4b86ff', stroke: '', opacity: 92, anim: 'zoomIn', start: 0.1, end: 6 },
      { kind: 'text', name: 'Badge', text: 'BARU', x: 22, y: 16, w: 30, fontSize: 48, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '900', textBg: '#ff3b6d', anim: 'popIn', start: 0.2, end: 6 },
      { kind: 'text', name: 'Nama Produk', text: 'NAMA PRODUK', x: 50, y: 70, w: 90, fontSize: 104, color: '#1a2033', stroke: '', strokeWidth: 0, fontWeight: '900', anim: 'slideUp', start: 0.4, end: 6 },
      { kind: 'text', name: 'Cta', text: 'Cek keranjang kuning sekarang!', x: 50, y: 82, w: 86, fontSize: 42, color: '#4b86ff', stroke: '', strokeWidth: 0, fontWeight: '700', anim: 'fadeIn', start: 0.8, end: 6 }
    ] },
  { id: 'countdown', name: 'Story Countdown', desc: 'Angka besar + ajakan', icon: '⏳', grad: 'linear-gradient(135deg,#0f0c29,#302b63 55%,#ff3b6d)', w: 1080, h: 1920, fps: 30, duration: 5,
    layers: [
      { kind: 'shape', shape: 'ring', name: 'Cincin', x: 50, y: 44, w: 78, h: 44, fill: '#ff4d8d', stroke: '#ffd166', strokeWidth: 10, opacity: 100, anim: 'pulse', start: 0, end: 5 },
      { kind: 'text', name: 'Angka', text: '3', x: 50, y: 44, w: 40, fontSize: 300, color: '#ffffff', stroke: '#ff3b6d', strokeWidth: 10, fontWeight: '900', anim: 'popIn', start: 0.1, end: 5 },
      { kind: 'text', name: 'Ajakan', text: 'BERSIAP-SIAP!', x: 50, y: 64, w: 86, fontSize: 86, color: '#ffd166', stroke: '#000000', strokeWidth: 5, fontWeight: '900', anim: 'slideUp', start: 0.5, end: 5 }
    ] },
  { id: 'tutorial', name: 'Tutorial Tips', desc: 'Langkah bernomor', icon: '💡', grad: 'linear-gradient(135deg,#22243a,#414a7a 55%,#2fd3a4)', w: 1080, h: 1920, fps: 30, duration: 7,
    layers: [
      { kind: 'shape', shape: 'rect', name: 'Header', x: 50, y: 20, w: 100, h: 40, radius: 0, fill: '#141a2c', stroke: '', opacity: 100, anim: '', start: 0, end: 7 },
      { kind: 'text', name: 'Judul Tips', text: 'TIPS CEPAT', x: 50, y: 16, w: 86, fontSize: 92, color: '#2fd3a4', stroke: '#000000', strokeWidth: 4, fontWeight: '900', anim: 'slideDown', start: 0.1, end: 7 },
      { kind: 'text', name: 'Langkah 1', text: '1. Tulis ide di AI Edit', x: 50, y: 62, w: 84, fontSize: 56, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'left', anim: 'slideLeft', start: 0.5, end: 7 },
      { kind: 'text', name: 'Langkah 2', text: '2. Tambah teks & efek', x: 50, y: 70, w: 84, fontSize: 56, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'left', anim: 'slideLeft', start: 0.9, end: 7 },
      { kind: 'text', name: 'Langkah 3', text: '3. Render & bagikan', x: 50, y: 78, w: 84, fontSize: 56, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'left', anim: 'slideLeft', start: 1.3, end: 7 }
    ] }
];
const findTemplate = id => TEMPLATES.find(t => t.id === id) || null;

const OBJ_PRESETS = [
  { id: 'title', name: 'Judul Besar', desc: 'Judul tebal dengan garis tepi', icon: 'Aa' },
  { id: 'subtitle', name: 'Subjudul', desc: 'Teks pendukung di tengah', icon: 'Tt' },
  { id: 'caption', name: 'Keterangan', desc: 'Caption bawah ala story', icon: '▤' },
  { id: 'emoji', name: 'Emoji', desc: 'Emoji besar yang lucu', icon: '😀' },
  { id: 'badge', name: 'Badge', desc: 'Label kecil dengan latar warna', icon: '★' },
  { id: 'lower3', name: 'Lower Third', desc: 'Nama + jabatan di bawah', icon: '▭' },
  { id: 'quote', name: 'Kutipan', desc: 'Kartu kutipan estetik', icon: '❝' },
  { id: 'cta', name: 'Tombol CTA', desc: 'Ajakan bertindak mencolok', icon: '➤' }
];

function addTemplateLayers(tpl) {
  if (!tpl || !Array.isArray(tpl.layers)) return 0;
  let n = 0, last = null;
  for (const spec of tpl.layers) {
    if (!spec) continue;
    const o = Object.assign({}, spec);
    const kind = o.kind; delete o.kind;
    if (kind === 'shape') last = addShapeLayer(o.shape || 'rect', o);
    else last = addTextLayer(o);
    n++;
    if (last) { last.name = String(spec.name || last.name || '').slice(0, 40) || last.name; O.last = last; }
  }
  if (O.last) S.sel = O.last.id;
  return n;
}
const O = { last: null };

function applyTemplate(tpl, opts = {}) {
  if (!tpl) return;
  if (!opts.keepProject) {
    resetProjectState({ name: tpl.name, width: tpl.w || 1080, height: tpl.h || 1920, fps: tpl.fps || 30, duration: tpl.duration || 6, background: (tpl.layers.find(l => l.kind === 'shape' && l.w === 100 && l.h === 100) || {}).fill || '#000000' });
  } else if (tpl.w && tpl.h) {
    /* tetap pakai proyek sekarang; templat ditambahkan sebagai layer */
  }
  S.histLock = true;
  O.last = null;
  const n = addTemplateLayers(tpl);
  S.histLock = false;
  commit('Template ' + tpl.name);
  refreshAll();
  if (opts.openEditor !== false) { setView('editor'); closeSheet(); if (O.last && O.last.type === 'text') openTool('text'); }
  toast(n + ' layer templat "' + tpl.name + '" ditambahkan', 'ok');
}

function addObjPreset(id) {
  let last = null;
  const wrap = fn => { S.histLock = true; last = fn(); S.histLock = false; return last; };
  if (id === 'title') last = addTextLayer({ name: 'Judul', text: 'JUDUL KEREN', x: 50, y: 30, w: 88, fontSize: 110, color: '#ffffff', stroke: '#000000', strokeWidth: 7, fontWeight: '900', anim: 'popIn', len: 4.5 });
  else if (id === 'subtitle') last = addTextLayer({ name: 'Subjudul', text: 'Subjudul menarik di sini', x: 50, y: 42, w: 78, fontSize: 56, color: '#ffffff', stroke: '#000000', strokeWidth: 4, fontWeight: '700', anim: 'slideUp', len: 4 });
  else if (id === 'caption') last = addTextLayer({ name: 'Keterangan', text: 'Tulis keterangan…', x: 50, y: 86, w: 86, fontSize: 42, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '600', anim: 'fadeIn', len: 4 });
  else if (id === 'emoji') last = addTextLayer({ name: 'Emoji', text: '😀', x: 50, y: 48, w: 50, fontSize: 200, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '900', anim: 'popIn', len: 3.5 });
  else if (id === 'badge') last = addTextLayer({ name: 'Badge', text: 'BARU', x: 24, y: 15, w: 34, fontSize: 46, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '900', textBg: '#ff3b6d', anim: 'popIn', len: 4 });
  else if (id === 'lower3') {
    wrap(() => { addShapeLayer('rect', { name: 'Strip Lower Third', x: 50, y: 84, w: 96, h: 15, radius: 18, fill: '#141a2c', stroke: '', strokeWidth: 0, opacity: 86, anim: 'slideUp', len: 4.5 }); return addTextLayer({ name: 'Nama', text: 'Nama Kamu', x: 42, y: 81, w: 70, fontSize: 58, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '900', align: 'left', anim: 'slideLeft', len: 4.5 }); });
    wrap(() => addTextLayer({ name: 'Jabatan', text: 'Kreator Konten', x: 42, y: 87, w: 70, fontSize: 34, color: '#8fb0ff', stroke: '', strokeWidth: 0, fontWeight: '600', align: 'left', anim: 'slideLeft', len: 4.5 }));
  }
  else if (id === 'quote') {
    wrap(() => addShapeLayer('rect', { name: 'Kartu Kutipan', x: 50, y: 46, w: 86, h: 26, radius: 44, fill: '#141a2c', stroke: '#7c5cff', strokeWidth: 5, opacity: 92, anim: 'popIn', len: 4.5 }));
    last = wrap(() => addTextLayer({ name: 'Kutipan', text: '“Kreativitas adalah\nkecerdasan yang bersenang-senang.”', x: 50, y: 46, w: 74, fontSize: 50, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '700', anim: 'fadeIn', len: 4.5 }));
  }
  else if (id === 'cta') last = addTextLayer({ name: 'CTA', text: 'IKUTI SEKARANG', x: 50, y: 80, w: 76, fontSize: 48, color: '#ffffff', stroke: '', strokeWidth: 0, fontWeight: '900', textBg: '#4b86ff', anim: 'zoomIn', len: 4 });
  else return;
  commit('Tambah objek');
  if (last) S.sel = last.id;
  refreshAll();
  closeSheet('sheetAdd');
  if (S.view === 'editor') { if (last) openTool(last.type === 'text' ? 'text' : 'transform'); }
  else setView('editor');
  toast('Objek ditambahkan ke timeline', 'ok');
}

/* ---------------- beranda: templat & proyek terbaru ---------------- */
const RECENT_KEY = 'alight_recent_v1';
function loadRecent() {
  try { const a = JSON.parse(localStorage.getItem(RECENT_KEY) || '[]'); return Array.isArray(a) ? a.filter(x => x && x.id && x.snap) : []; }
  catch (e) { return []; }
}
function saveRecent(list) { try { localStorage.setItem(RECENT_KEY, JSON.stringify(list.slice(0, 12))); } catch (e) { /* ignore */ } }
function recentList() { if (!Array.isArray(S.recent)) S.recent = loadRecent(); return S.recent; }
let persistTimer = 0;
function schedulePersistRecent() {
  if (S.view !== 'editor') return;
  clearTimeout(persistTimer);
  persistTimer = setTimeout(() => { try { persistRecent(); } catch (e) { /* ignore */ } }, 300);
}
function persistRecent() {
  try {
    if (S.histLock) return;
    const snap = JSON.parse(snapshotProject());
    if (!snap.layers || !snap.layers.length) return;
    for (const l of snap.layers) delete l.mediaId;
    const list = recentList().slice();
    if (!S.recentId) S.recentId = uid('prj');
    const oldIdx = list.findIndex(r => r.id === S.recentId);
    if (oldIdx >= 0) list.splice(oldIdx, 1);
    list.unshift({ id: S.recentId, name: snap.name || 'Proyek', at: Date.now(), snap, icon: '🎬' });
    S.recent = list.slice(0, 12);
    saveRecent(S.recent);
    renderRecent();
  } catch (e) { /* ignore */ }
}
function renderHome() {
  const row = $('#templateRow');
  if (row) {
    row.innerHTML = TEMPLATES.map(t =>
      '<button class="tpl-card" type="button" data-tpl="' + E(t.id) + '" title="' + E(t.name + ' — ' + t.desc) + '">' +
      '<span class="tpl-thumb" style="background:' + E(t.grad) + '"><span class="tpl-badge">' + t.icon + '</span><b>' + E(t.name) + '</b></span>' +
      '<span class="tpl-name">' + E(t.name) + '</span><span class="tpl-desc">' + E(t.desc) + '</span></button>').join('');
  }
  renderRecent();
}
function renderRecent() {
  const el = $('#recentList'); if (!el) return;
  const list = recentList();
  if (!list.length) {
    el.innerHTML = '<div class="empty-hint">Belum ada proyek. Ketuk <b>＋ Buat Proyek Baru</b> atau pilih templat di atas untuk mulai membuat video pertamamu.</div>';
    return;
  }
  el.innerHTML = list.map((r, i) => {
    const snap = r.snap || {};
    const n = Array.isArray(snap.layers) ? snap.layers.length : 0;
    const sub = (snap.width ? snap.width + '×' + snap.height + ' · ' : '') + n + ' layer · ' + relTime(r.at);
    return '<div class="recent-card" data-recent="' + E(r.id) + '" role="button" tabindex="0">' +
      '<span class="rc-thumb">' + E(r.icon || '🎬') + '</span>' +
      '<span class="rc-meta"><span class="rc-name">' + E(r.name || 'Proyek') + '</span><span class="rc-sub">' + E(sub) + '</span>' +
      (i === 0 ? '<span class="rc-now">● TERAKHIR DIEDIT</span>' : '') + '</span>' +
      '<button class="rc-del" type="button" data-recent-del="' + E(r.id) + '" title="Hapus dari daftar">✕</button></div>';
  }).join('');
}
function openRecent(id) {
  const list = recentList();
  const item = list.find(r => r.id === id);
  if (!item || !item.snap) { toast('Proyek tidak ditemukan di daftar terbaru', 'err'); return; }
  try {
    pause();
    for (const l of S.project.layers) releaseLayerRuntime(l);
    for (const k of Object.keys(S.runtime)) delete S.runtime[k];
    const p = item.snap;
    S.project = Object.assign(newProject(), {
      name: String(p.name || item.name || 'Proyek').slice(0, 80),
      width: clamp(Math.round(num(p.width, 1080)), 16, 7680), height: clamp(Math.round(num(p.height, 1920)), 16, 7680),
      fps: clamp(Math.round(num(p.fps, 30)), 1, 120), duration: clamp(num(p.duration, 10), 1, 600),
      background: isColor(p.background) ? p.background : '#000000',
      layers: (Array.isArray(p.layers) ? p.layers : []).filter(l => l && typeof l === 'object').map(normalizeLayer),
      effects: (Array.isArray(p.effects) ? p.effects : []).filter(x => x && typeof x === 'object').map(x => ({
        id: x.id || uid('ef'), type: String(x.type || 'vignette'), start: clamp(num(x.start, 0), 0, 36000),
        end: Math.max(0.2, clamp(num(x.end, p.duration), 0, 36000)), intensity: clamp(num(x.intensity, 0.5), 0, 1)
      }))
    });
    for (const l of S.project.layers) relinkMedia(l);
    S.sel = null; S.time = 0; S.tool = null; S.xml = null; S.result = null; S.recentId = item.id;
    S.history = []; S.histIdx = -1; commit('Buka proyek');
    hidePanelHead(); closeSheet();
    setView('editor');
    refreshAll();
    resizeStage();
    updateHistoryButtons();
    toast('Proyek "' + S.project.name + '" dibuka (' + S.project.layers.length + ' layer)', 'ok');
    if (S.project.layers.length) {
      const top = S.project.layers[S.project.layers.length - 1];
      selectLayer(top.id);
      if (top.type === 'text') openTool('text');
    }
  } catch (e) { toast('Gagal membuka proyek: ' + (e && e.message || e), 'err'); }
}
function removeRecent(id) {
  S.recent = recentList().filter(r => r.id !== id);
  saveRecent(S.recent);
  if (S.recentId === id) S.recentId = null;
  renderRecent();
}
function relinkMedia(l) {
  if (!l || !['video', 'image', 'audio'].includes(l.type)) return;
  let m = l.mediaId ? S.media.find(x => x.id === l.mediaId) : null;
  if (!m && l.fileName) m = S.media.find(x => x.name === l.fileName);
  if (m) { l.mediaId = m.id; attachRuntime(l, m.file); } else l.mediaId = '';
}

/* ---------------- proyek baru ---------------- */
function resetProjectState(opts = {}) {
  pause();
  for (const l of S.project.layers) releaseLayerRuntime(l);
  for (const k of Object.keys(S.runtime)) delete S.runtime[k];
  S.project = newProject();
  S.project.name = String(opts.name || S.project.name).slice(0, 80);
  S.project.width = clamp(Math.round(num(opts.width, 1080)), 16, 7680);
  S.project.height = clamp(Math.round(num(opts.height, 1920)), 16, 7680);
  S.project.fps = clamp(Math.round(num(opts.fps, 30)), 1, 120);
  S.project.duration = clamp(num(opts.duration, 10), 1, 600);
  S.project.background = isColor(opts.background) ? opts.background : '#000000';
  S.project.layers = []; S.project.effects = [];
  S.sel = null; S.time = 0; S.tool = null; S.xml = null; S.result = null; S.recentId = null;
  S.history = []; S.histIdx = -1;
}
function readNewProjectForm() {
  let name = ($('#npName') && $('#npName').value || '').trim().replace(/\s+/g, ' ').slice(0, 60) || 'Proyek Baru';
  const res = Math.max(240, Math.round(num($('#npRes') && $('#npRes').value, 1080)));
  const fps = clamp(Math.round(num($('#npFps') && $('#npFps').value, 30)), 1, 120);
  const bg = isColor($('#npBg') && $('#npBg').value) ? $('#npBg').value : '#000000';
  let ratio, cw = 0, ch = 0;
  if (S.npAspect === 'custom') {
    cw = clamp(Math.round(num($('#npW') && $('#npW').value, 1080)), 16, 7680);
    ch = clamp(Math.round(num($('#npH') && $('#npH').value, 1920)), 16, 7680);
    ratio = cw / ch;
  } else {
    const parts = String(S.npAspect || '9:16').split(':').map(Number);
    ratio = (parts[0] > 0 && parts[1] > 0) ? parts[0] / parts[1] : 9 / 16;
  }
  let w, h;
  if (S.npAspect === 'custom') { w = cw; h = ch; }
  else if (ratio >= 1) { h = res; w = Math.round(res * ratio / 2) * 2; }
  else { w = res; h = Math.round(res / ratio / 2) * 2; }
  return { name, w: clamp(w, 16, 7680), h: clamp(h, 16, 7680), fps, bg, ratio, res, template: S.npElement && S.npElement !== 'kosong' ? S.npElement : null };
}
function refreshNpUI() {
  $$('#npAspects [data-np-aspect]').forEach(b => b.classList.toggle('on', b.getAttribute('data-np-aspect') === S.npAspect));
  const cus = $('#npCustom'); if (cus) cus.classList.toggle('hidden', S.npAspect !== 'custom');
  const f = readNewProjectForm();
  const sz = $('#npSize'); if (sz) sz.textContent = f.w + ' × ' + f.h;
  const sw = $('#npBgSw'); if (sw) sw.style.background = color6(f.bg, '#000000');
  const tabs = document.querySelector('.np-tabs');
  if (tabs) $$('.np-tab', tabs).forEach(b => b.classList.toggle('on', b.getAttribute('data-nptab') === (S.npTab || 'proyek')));
  const paneP = $('#npPaneProyek'), paneE = $('#npPaneElemen');
  if (paneP) paneP.classList.toggle('hidden', (S.npTab || 'proyek') !== 'proyek');
  if (paneE) paneE.classList.toggle('hidden', (S.npTab || 'proyek') !== 'elemen');
  const grid = $('#npElemenGrid');
  if (grid) {
    const els = [{ id: 'kosong', name: 'Mulai Kosong', icon: '∅' }].concat(TEMPLATES.map(t => ({ id: t.id, name: t.name, icon: t.icon })));
    grid.innerHTML = els.map(e => '<button class="np-el-card' + (S.npElement === e.id ? ' on' : '') + '" type="button" data-np-el="' + E(e.id) + '"><span>' + e.icon + '</span>' + E(e.name) + '</button>').join('');
  }
}
function bumpProjectName(name) {
  const s = String(name || 'Proyek Baru 1').trim();
  const m = /^(.*?)(\d+)$/.exec(s);
  if (m) return (m[1] + (parseInt(m[2], 10) + 1)).slice(0, 58);
  return (s + ' 2').slice(0, 58);
}
function createNewProject() {
  const f = readNewProjectForm();
  resetProjectState({ name: f.name, width: f.w, height: f.h, fps: f.fps, duration: 10, background: f.bg });
  const tpl = f.template ? findTemplate(f.template) : null;
  S.histLock = true; O.last = null;
  let n = 0;
  if (tpl) {
    if (tpl.w && tpl.h) { /* rasio proyek tetap sesuai form pengguna */ }
    n = addTemplateLayers(tpl);
    S.project.duration = Math.max(S.project.duration, num(tpl.duration, 0));
  }
  S.histLock = false;
  commit('Buat proyek');
  closeSheet('sheetNewProject');
  setView('editor');
  refreshAll();
  resizeStage();
  updateHistoryButtons();
  if (S.project.layers.length) { const top = S.project.layers[S.project.layers.length - 1]; selectLayer(top.id); if (top.type === 'text') openTool('text'); }
  if (!S.project.layers.length) openSheet('sheetAdd');
  toast('Proyek "' + S.project.name + '" dibuat (' + f.w + '×' + f.h + ' · ' + f.fps + ' fps)' + (n ? ' + ' + n + ' layer templat' : ''), 'ok');
  const nn = $('#npName'); if (nn) nn.value = bumpProjectName(f.name);
  schedulePersistRecent();
}
function syncNpBg() {
  const sw = $('#npBgSw'), sel = $('#npBg');
  if (sw && sel) sw.style.background = color6(sel.value, '#000000');
}

/* ---------------- dock tool: daftar & panel properti ---------------- */
const TOOLS = {
  color: { name: 'Warna & Isi', icon: 'color', tip: 'Warna, gradasi & penyesuaian warna' },
  border: { name: 'Batas & Bayangan', icon: 'border', tip: 'Garis tepi, radius & bayangan' },
  blend: { name: 'Blend & Opacity', icon: 'blend', tip: 'Mode campur & opasitas' },
  transform: { name: 'Pindah & Transform', icon: 'move', tip: 'Posisi, skala, rotasi & waktu' },
  shape: { name: 'Edit Bentuk', icon: 'shape', tip: 'Jenis bentuk, ukuran & sudut' },
  text: { name: 'Teks', icon: 'text', tip: 'Isi teks, font, warna & gaya' },
  media: { name: 'Media', icon: 'media', tip: 'Isi media, kecepatan, volume & trim' },
  anim: { name: 'Animasi & Keyframe', icon: 'anim', tip: 'Animasi masuk & keyframe kustom' }
};
const DOCK_ORDER = ['color', 'border', 'blend', 'transform', 'shape', 'text', 'media', 'anim'];
function toolListFor(l) {
  if (!l) return [];
  if (l.type === 'text') return ['color', 'border', 'blend', 'transform', 'text', 'anim'];
  if (l.type === 'shape') return ['color', 'border', 'blend', 'transform', 'shape', 'anim'];
  if (l.type === 'video' || l.type === 'image') return ['color', 'border', 'blend', 'transform', 'media', 'anim'];
  if (l.type === 'audio') return ['media', 'anim'];
  return ['transform', 'anim'];
}
function renderDock() {
  const main = $('#dockMain'); if (!main) return;
  const l = selLayer();
  const avail = l ? toolListFor(l) : [];
  let h = '<button class="dock-btn dock-add" type="button" data-sheet="sheetAdd" title="Tambah layer"><span class="dock-ic">' + ICONS.plus + '</span><span class="dl">Tambah</span></button>';
  h += '<button class="dock-btn" type="button" data-sheet="sheetLayers" title="Daftar layer"><span class="dock-ic">' + ICONS.layers + '</span><span class="dl">Layer</span></button>';
  for (const t of DOCK_ORDER) {
    const def = TOOLS[t];
    const on = S.tool === t && !!l && avail.includes(t);
    const locked = !l || !avail.includes(t);
    h += '<button class="dock-btn' + (on ? ' on' : '') + (locked ? ' locked' : '') + '" type="button" data-tool="' + t + '" title="' + E(def.name + ' — ' + def.tip) + '"' + (locked ? ' data-locked="1"' : '') + '>' +
      '<span class="dock-ic">' + ICONS[def.icon] + '</span><span class="dl">' + E(def.name) + '</span></button>';
  }
  main.innerHTML = h;
}
function showPanelHead() {
  const h = $('#panelHead'); if (h) h.classList.remove('hidden');
  const ev = $('#editorView'); if (ev) ev.classList.add('panel-open');
  const t = $('#panelTitle'); if (t) t.textContent = TOOLS[S.tool] ? TOOLS[S.tool].name : 'Properti';
}
function hidePanelHead() {
  const h = $('#panelHead'); if (h) h.classList.add('hidden');
  const ev = $('#editorView'); if (ev) ev.classList.remove('panel-open');
}
function openTool(name) {
  const l = selLayer();
  if (!TOOLS[name]) return;
  if (!l) { toast('Ketuk layer di kanvas atau timeline dulu untuk memakai tool ' + TOOLS[name].name, 'err'); return; }
  if (!toolListFor(l).includes(name)) { toast('Tool ' + TOOLS[name].name + ' tidak tersedia untuk layer ' + l.type, 'err'); return; }
  if (S.tool !== name) {
    S.tool = name;
    if (name === 'color') {
      S.colorTarget = l.type === 'text' ? 'color' : 'fill';
      S.pickLayer = null;
    }
  }
  showPanelHead(); renderDock(); renderDockPanel();
  const dp = $('#dockPanel'); if (dp) dp.classList.remove('hidden');
  requestResize();
}
function closeTool() {
  S.tool = null;
  const dp = $('#dockPanel'); if (dp) { dp.classList.add('hidden'); dp.innerHTML = ''; }
  hidePanelHead(); renderDock(); requestResize();
}

/* ---------------- field properti ---------------- */
const fmtNum = v => { const n = Math.round(num(v, 0) * 100) / 100; return String(n); };
function rangeField(label, key, value, min, max, step, opts = {}) {
  const v = Math.round(num(value, 0) * 100) / 100;
  return '<div class="tp-field">' +
    '<div class="tp-field-head"><span class="tp-label">' + E(label) + '</span>' +
    (opts.kf ? '<button type="button" class="kf-btn" data-kf="' + key + '" title="Tambah/hapus keyframe di waktu sekarang">◆ KF</button>' : '') +
    '<span class="tp-val" data-kv="' + key + '" data-unit="' + E(opts.unit || '') + '">' + fmtNum(v) + E(opts.unit || '') + '</span></div>' +
    '<div class="tp-numrow"><input class="tp-slider" type="range" min="' + min + '" max="' + max + '" step="' + step + '" value="' + v + '" data-k="' + key + '" aria-label="' + E(label) + '">' +
    '<input class="tp-num" type="number" min="' + min + '" max="' + max + '" step="' + step + '" value="' + v + '" data-k="' + key + '" aria-label="' + E(label) + ' (angka)"></div></div>';
}
function selectRow(label, key, value, options) {
  const o = options.map(op => {
    const v = Array.isArray(op) ? op[0] : op.id, lab = Array.isArray(op) ? op[1] : (op.label || op.name || op.id);
    return '<option value="' + E(v) + '"' + (String(v) === String(value == null ? '' : value) ? ' selected' : '') + '>' + E(lab) + '</option>';
  }).join('');
  return '<div class="tp-field"><label class="tp-label" for="sel_' + key + '">' + E(label) + '</label><select class="sel" id="sel_' + key + '" data-set="' + key + '">' + o + '</select></div>';
}
function chipSet(key, value, options) {
  return options.map(op => {
    const v = Array.isArray(op) ? op[0] : op.id, lab = Array.isArray(op) ? op[1] : (op.label || op.name || op.id);
    const on = String(v) === String(value == null ? '' : value);
    return '<button type="button" class="tp-chip' + (on ? ' on' : '') + '" data-set="' + key + '" data-val="' + E(v) + '">' + E(lab) + '</button>';
  }).join('');
}
function syncSiblingInputs(root, key, value, source) {
  $$('[data-k="' + key + '"]', root).forEach(el => {
    if (el === source || el.tagName === 'TEXTAREA' || el.type === 'checkbox' || el.type === 'color') return;
    el.value = String(value);
  });
  $$('[data-kv="' + key + '"]', root).forEach(el => { el.textContent = fmtNum(value) + (el.getAttribute('data-unit') || ''); });
}
function syncShadowInputs(root, key, value, source) {
  $$('[data-shadow="' + key + '"]', root).forEach(el => { if (el !== source) el.value = String(value); });
}
function applyLayerSet(l, key, val) {
  if (!l) return;
  if (key === 'blend') l.blend = String(val || 'source-over');
  else if (key === 'anim') l.anim = String(val || '');
  else if (key === 'align') l.align = ['left', 'center', 'right'].includes(val) ? val : 'center';
  else if (key === 'fontWeight') l.fontWeight = String(val || '900').replace(/[^0-9a-zA-Z]/g, '') || '900';
  else if (key === 'fontFamily') l.fontFamily = String(val || '').slice(0, 140);
  else if (key === 'fit') l.fit = val === 'contain' ? 'contain' : 'cover';
  else if (key === 'strokeCap') l.strokeCap = ['round', 'butt', 'square'].includes(val) ? val : 'round';
  else if (key === 'strokeJoin') l.strokeJoin = ['round', 'bevel', 'miter'].includes(val) ? val : 'round';
  else if (key === 'shape') { if (l.type === 'shape') l.shape = SHAPE_NAMES[val] ? val : 'rect'; }
  else return;
  commit('Ubah ' + key);
  refreshAll();
  schedulePersistRecent();
}

/* ---------------- warna: state & helper ---------------- */
const SWATCHES = ['#ffffff', '#000000', '#ff3b6d', '#ff8a3d', '#ffd166', '#2fd3a4', '#23c4a7', '#4b86ff', '#7c5cff', '#c06bff', '#ff4d8d', '#f43f5e', '#ef4444', '#f97316', '#eab308', '#22c55e', '#06b6d4', '#3b82f6'];
const FILTER_PRESETS = [
  { id: 'cinematic', name: 'Sinematik', icon: '🎞', filter: { contrast: 112, saturate: 88, brightness: 96 } },
  { id: 'vintage', name: 'Vintage', icon: '📼', filter: { sepia: 38, contrast: 94, saturate: 82, brightness: 104 } },
  { id: 'bw', name: 'Hitam Putih', icon: '◑', filter: { grayscale: 100, contrast: 122, brightness: 102 } },
  { id: 'warm', name: 'Hangat', icon: '☀', filter: { sepia: 16, saturate: 118, brightness: 105 } },
  { id: 'cool', name: 'Dingin', icon: '❄', filter: { hue: -12, saturate: 112, brightness: 102 } },
  { id: 'vivid', name: 'Vivid', icon: '✨', filter: { contrast: 116, saturate: 140, brightness: 104 } }
];
const FONT_FAMILIES = [
  ["'Segoe UI', Inter, system-ui, sans-serif", 'Segoe UI / Inter (modern)'],
  ['Arial, Helvetica, sans-serif', 'Arial'],
  ['Impact, Haettenschweiler, sans-serif', 'Impact (tebal)'],
  ['Georgia, serif', 'Georgia (serif)'],
  ["'Trebuchet MS', sans-serif", 'Trebuchet MS'],
  ["'Courier New', monospace", 'Courier New (mono)'],
  ['Verdana, Geneva, sans-serif', 'Verdana'],
  ["'Comic Sans MS', cursive", 'Comic Sans'],
  ["'Times New Roman', serif", 'Times New Roman']
];
function colorTargets(l) {
  if (!l) return [];
  if (l.type === 'text') {
    const t = [['color', 'Teks'], ['stroke', 'Garis Tepi']];
    if (l.textBg) t.push(['textBg', 'Latar Teks']);
    else t.push(['textBg', 'Latar Teks']);
    return t;
  }
  if (l.type === 'shape') return [['fill', 'Isi'], ['stroke', 'Garis Tepi']];
  return [];
}
function currentTargetColor(l) {
  if (!l) return '#ffffff';
  if (S.colorTarget === 'fill') return l.fill || '#ff3b6d';
  if (S.colorTarget === 'stroke') return l.stroke || '#ffffff';
  if (S.colorTarget === 'color') return l.color || '#ffffff';
  if (S.colorTarget === 'textBg') return l.textBg || '#000000';
  return '#ffffff';
}
function setPickFromColor(str) {
  const c = parseColor(str); if (!c) return;
  const hsv = rgbToHsv(c.r, c.g, c.b);
  S.pick = { h: hsv.h, s: hsv.s, v: hsv.v, a: c.a };
}
function pickColor() {
  const rgb = hsvToRgb(S.pick.h, S.pick.s, S.pick.v);
  return colorString(rgb, S.pick.a);
}
function pickHex6() {
  const rgb = hsvToRgb(S.pick.h, S.pick.s, S.pick.v);
  return rgbToHex(rgb.r, rgb.g, rgb.b);
}
function cpSlider(k, label, min, max, step, val, unit) {
  return '<div class="cp-slider-row"><label><span>' + E(label) + '</span><b data-cpv="' + k + '">' + Math.round(val) + unit + '</b></label>' +
    '<input type="range" min="' + min + '" max="' + max + '" step="' + step + '" value="' + Math.round(val) + '" data-cp="' + k + '" aria-label="' + E(label) + '"></div>';
}
function drawColorWheel() {
  const cv = $('#cpWheel'); if (!cv) return;
  const ctx = cv.getContext('2d'); const W = cv.width, H = cv.height, R = W / 2, cx = R, cy = R;
  const img = ctx.createImageData(W, H); const d = img.data; const v = clamp(S.pick.v, 0, 100) / 100;
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const dx = (x + 0.5 - cx) / (R - 2), dy = (y + 0.5 - cy) / (R - 2);
      const dist = Math.sqrt(dx * dx + dy * dy);
      const i = (y * W + x) * 4;
      if (dist > 1) { d[i + 3] = 0; continue; }
      let h = Math.atan2(dy, dx) * 180 / Math.PI; if (h < 0) h += 360;
      const rgb = hsvToRgb(h, Math.min(1, dist) * 100, v * 100);
      d[i] = rgb.r; d[i + 1] = rgb.g; d[i + 2] = rgb.b;
      d[i + 3] = dist > 0.985 ? Math.round(clamp((1 - dist) / 0.015, 0, 1) * 255) : 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const ang = S.pick.h * Math.PI / 180, rr = clamp(S.pick.s, 0, 100) / 100 * (R - 4);
  const mx = cx + Math.cos(ang) * rr, my = cy + Math.sin(ang) * rr;
  ctx.beginPath(); ctx.arc(mx, my, 8, 0, Math.PI * 2); ctx.lineWidth = 3.5; ctx.strokeStyle = '#0b0f1c'; ctx.stroke();
  ctx.beginPath(); ctx.arc(mx, my, 8, 0, Math.PI * 2); ctx.lineWidth = 2; ctx.strokeStyle = '#ffffff'; ctx.stroke();
}
function applyPickToLayer() {
  const l = selLayer(); if (!l) return;
  const hex = pickColor(); const c = S.colorTarget;
  if (l.type === 'text') {
    if (c === 'textBg') l.textBg = hex; else if (c === 'stroke') l.stroke = hex; else l.color = hex;
  } else if (l.type === 'shape') {
    if (c === 'stroke') l.stroke = hex; else l.fill = hex;
  } else return;
  const root = $('#dockPanel');
  if (root) {
    const prev = $('#cpPreview'); if (prev) { if (prev.firstElementChild) prev.firstElementChild.style.background = hex; prev.style.background = hex; }
    const hi = $('#cpHex'); if (hi && document.activeElement !== hi) hi.value = pickHex6().toUpperCase();
    const setv = (k, v) => {
      const el = root.querySelector('[data-cp="' + k + '"]'); if (el && document.activeElement !== el) el.value = String(Math.round(v));
      const lab = root.querySelector('[data-cpv="' + k + '"]'); if (lab) lab.textContent = Math.round(v) + (k === 'h' ? '°' : '%');
    };
    setv('h', S.pick.h); setv('s', S.pick.s); setv('v', S.pick.v); setv('a', S.pick.a);
    const hx = pickHex6().toLowerCase();
    $$('[data-color-pick]', root).forEach(b => b.classList.toggle('on', String(b.getAttribute('data-color-pick')).toLowerCase() === hx));
  }
  drawColorWheel(); draw(); schedulePersistRecent();
}
function bindColorWheel() {
  const cv = $('#cpWheel'); if (!cv) return;
  drawColorWheel();
  let dragging = false;
  const setFromEvent = e => {
    const r = cv.getBoundingClientRect();
    const x = (e.clientX - r.left) / Math.max(1, r.width) * 2 - 1, y = (e.clientY - r.top) / Math.max(1, r.height) * 2 - 1;
    let ang = Math.atan2(y, x) * 180 / Math.PI; if (ang < 0) ang += 360;
    S.pick.h = ang; S.pick.s = Math.min(1, Math.hypot(x, y)) * 100;
    applyPickToLayer();
  };
  cv.addEventListener('pointerdown', e => { e.preventDefault(); dragging = true; try { cv.setPointerCapture(e.pointerId); } catch (err) { /* ignore */ } setFromEvent(e); });
  cv.addEventListener('pointermove', e => { if (dragging) setFromEvent(e); });
  const end = () => { if (!dragging) return; dragging = false; commit('Ubah warna'); schedulePersistRecent(); };
  cv.addEventListener('pointerup', end); cv.addEventListener('pointercancel', end);
}
async function pickWithEyedropper() {
  try {
    if (!window.EyeDropper) { toast('Pipet warna tidak didukung browser ini — gunakan roda warna atau kode HEX', 'err'); return; }
    const res = await new window.EyeDropper().open();
    if (res && res.sRGBHex) {
      setPickFromColor(res.sRGBHex); S.pick.a = 100; applyPickToLayer(); commit('Warna pipet'); schedulePersistRecent();
      toast('Warna diambil: ' + String(res.sRGBHex).toUpperCase(), 'ok');
    }
  } catch (e) { /* dibatalkan pengguna */ }
}

/* ---------------- HTML tiap tool ---------------- */
function shapeSvg(kind) {
  const open = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round">';
  let inner = '';
  if (kind === 'rect') inner = '<rect x="4" y="6" width="16" height="12" rx="3"/>';
  else if (kind === 'ellipse') inner = '<ellipse cx="12" cy="12" rx="8" ry="5.5"/>';
  else if (kind === 'circle') inner = '<circle cx="12" cy="12" r="7"/>';
  else if (kind === 'triangle') inner = '<path d="M12 4 20 19H4z"/>';
  else if (kind === 'diamond') inner = '<path d="M12 3 21 12 12 21 3 12z"/>';
  else if (kind === 'pentagon') inner = '<path d="M12 3 20.5 9.2 17.3 19.3H6.7L3.5 9.2z"/>';
  else if (kind === 'hexagon') inner = '<path d="M7.5 4h9L21 12l-4.5 8h-9L3 12z"/>';
  else if (kind === 'star') inner = '<path d="m12 3 2.7 5.6 6.1.8-4.5 4.3 1.1 6-5.4-2.9L6.6 19.7l1.1-6L3.2 9.4l6.1-.8z"/>';
  else if (kind === 'ring') inner = '<circle cx="12" cy="12" r="7.5"/><circle cx="12" cy="12" r="3.4"/>';
  else if (kind === 'plus') inner = '<path d="M9 4h6v5h5v6h-5v5H9v-5H4V9h5z"/>';
  else if (kind === 'line') inner = '<path d="M4 19 20 5"/>';
  return open + inner + '</svg>';
}
const SHAPE_OPTIONS = [['rect', 'Kotak'], ['ellipse', 'Elips'], ['circle', 'Lingkaran'], ['triangle', 'Segitiga'], ['diamond', 'Wajik'], ['pentagon', 'Segi 5'], ['hexagon', 'Segi 6'], ['star', 'Bintang'], ['ring', 'Cincin'], ['plus', 'Plus'], ['line', 'Garis']];
const BLEND_GROUPS = [
  { name: 'Normal', desc: 'Tanpa efek campur', modes: ['source-over'] },
  { name: 'Terangkan', desc: 'Lighten — mencerahkan di atas layer bawah', modes: ['screen', 'lighten', 'color-dodge', 'lighter'] },
  { name: 'Gelapkan', desc: 'Darken — menggabungkan warna lebih gelap', modes: ['multiply', 'darken'] },
  { name: 'Kontras', desc: 'Overlay & soft light', modes: ['overlay', 'soft-light'] },
  { name: 'Lainnya', desc: 'Difference & hue', modes: ['difference', 'hue'] }
];
const BLEND_LABEL = new Map(BLEND_MODES);

function filterSlidersHtml(l) {
  return FILTER_DEFS.map(fd => {
    const v = num(l.filter && l.filter[fd.key], fd.def);
    return '<div class="filter-row"><div class="fl"><span>' + E(fd.label) + '</span><b data-fv="' + fd.key + '">' + v + E(fd.unit || '') + '</b></div>' +
      '<input type="range" class="tp-slider" min="' + fd.min + '" max="' + fd.max + '" step="' + (fd.key === 'blur' ? 0.5 : 1) + '" value="' + v + '" data-fk="' + fd.key + '" aria-label="' + E(fd.label) + '"></div>';
  }).join('');
}

function toolColorHtml(l) {
  if (l.type === 'video' || l.type === 'image') {
    let h = '<div class="tp-sec"><div class="tp-title"><span>Penyesuaian Warna</span><span class="pill">Filter</span></div>' +
      '<div class="tp-chips" style="margin-bottom:9px">' + FILTER_PRESETS.map(p => '<button type="button" class="tp-chip" data-act="filter-preset" data-val="' + p.id + '">' + p.icon + ' ' + E(p.name) + '</button>').join('') + '</div>' +
      filterSlidersHtml(l) + '</div>' +
      '<div class="tp-sec"><div class="note">Layer media memakai <b>filter warna</b>: atur kecerahan, kontras, saturasi, hingga blur. Untuk tint &amp; warna isian gunakan layer bentuk atau teks.</div></div>';
    return h;
  }
  const targets = colorTargets(l);
  if (!targets.some(t => t[0] === S.colorTarget)) S.colorTarget = targets[0] ? targets[0][0] : 'color';
  const hex = pickHex6();
  let h = '<div class="tp-sec"><div class="tp-title"><span>Warna &amp; Isi</span><span class="pill">' + E(l.type) + '</span></div>' +
    '<div class="seg" role="tablist" style="margin-bottom:9px">' + targets.map(t => '<button type="button" class="seg-btn' + (S.colorTarget === t[0] ? ' on' : '') + '" data-seg="' + t[0] + '">' + E(t[1]) + '</button>').join('') + '</div>' +
    '<div class="color-top">' +
      '<span class="color-preview" id="cpPreview"><i style="background:' + E(pickColor()) + '"></i></span>' +
      '<div class="color-hex-wrap"><div class="tp-label">Kode HEX</div><input class="in cp-hex" id="cpHex" data-cp="hex" value="' + E(hex) + '" maxlength="9" spellcheck="false" autocomplete="off" aria-label="Kode warna hex">' +
      '<div class="cp-quick"><button type="button" class="tp-chip" id="btnEyeDropper" data-act="eyedropper" title="Ambil warna dari layar (bila didukung)">' + ICONS.dropper + ' Pipet warna</button></div></div>' +
    '</div>' +
    '<div class="cp-wheel-row">' +
      '<canvas class="cp-wheel" id="cpWheel" width="276" height="276" aria-label="Roda warna"></canvas>' +
      '<div class="cp-sliders">' +
        cpSlider('h', 'Hue', 0, 360, 1, S.pick.h, '°') +
        cpSlider('s', 'Saturasi', 0, 100, 1, S.pick.s, '%') +
        cpSlider('v', 'Kecerahan', 0, 100, 1, S.pick.v, '%') +
        cpSlider('a', 'Alfa', 0, 100, 1, S.pick.a, '%') +
      '</div>' +
    '</div>' +
    '<div class="tp-label">Warna populer</div>' +
    '<div class="swatch-grid">' + SWATCHES.map(c => '<button type="button" class="swatch' + (c.toLowerCase() === hex.toLowerCase() ? ' on' : '') + '" data-color-pick="' + c + '" style="background:' + c + '" title="' + c + '" aria-label="Warna ' + c + '"></button>').join('') + '</div>' +
    '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Penyesuaian Warna</span><button type="button" class="btn small" data-act="reset-filter">Reset</button></div>' + filterSlidersHtml(l) + '</div>';
  return h;
}

function toolBorderHtml(l) {
  const sh = l.shadow && typeof l.shadow === 'object' ? l.shadow : null;
  const sw = num(l.strokeWidth, 0);
  let h = '<div class="tp-sec"><div class="tp-title"><span>Garis Tepi / Batas</span><span class="pill' + (sw > 0 ? ' ok' : '') + '">' + (sw > 0 ? 'aktif' : 'nonaktif') + '</span></div>' +
    '<div class="tp-row">' +
      '<div class="tp-field"><label class="tp-label">Warna garis</label><input type="color" class="tp-color" data-k="stroke" value="' + color6(l.stroke, l.type === 'shape' ? '#ffffff' : '#000000') + '"></div>' +
      '<div class="tp-field"><label class="tp-label">Tebal garis</label><div class="tp-numrow"><input class="tp-slider" type="range" min="0" max="40" step="0.5" value="' + sw + '" data-k="strokeWidth"><input class="tp-num" type="number" min="0" max="40" step="0.5" value="' + sw + '" data-k="strokeWidth"></div></div>' +
    '</div>';
  if (l.type === 'shape' || l.type === 'line') {
    h += '<div class="tp-label">Ujung garis (cap)</div><div class="tp-chips" style="margin-bottom:6px">' + chipSet('strokeCap', l.strokeCap || 'round', [['round', 'Bulat'], ['butt', 'Datar'], ['square', 'Kotak']]) + '</div>' +
      '<div class="tp-label">Sudut sambungan (join)</div><div class="tp-chips" style="margin-bottom:6px">' + chipSet('strokeJoin', l.strokeJoin || 'round', [['round', 'Bulat'], ['bevel', 'Miring'], ['miter', 'Tajam']]) + '</div>' +
      rangeField('Sudut membulat (radius)', 'radius', num(l.radius, 24), 0, 500, 1, { unit: 'px' });
  }
  h += '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Bayangan (Shadow)</span><button type="button" class="btn small' + (sh ? ' danger' : '') + '" data-act="shadow-toggle">' + (sh ? 'Matikan' : 'Aktifkan') + '</button></div>';
  if (!sh) h += '<div class="note">Bayangan belum aktif. Ketuk <b>Aktifkan</b> untuk memberi bayangan lembut pada layer.</div>';
  else {
    h += '<div class="tp-row">' +
      '<div class="tp-field"><label class="tp-label">Warna bayangan</label><input type="color" class="tp-color" data-shadowcolor="1" value="' + color6(sh.color, '#000000') + '"></div>' +
      '<div class="tp-field"><label class="tp-label">Blur</label><div class="tp-numrow"><input class="tp-slider" type="range" min="0" max="120" step="1" value="' + num(sh.blur, 18) + '" data-shadow="blur"><input class="tp-num" type="number" min="0" max="120" step="1" value="' + num(sh.blur, 18) + '" data-shadow="blur"></div></div>' +
      '</div>' +
      '<div class="tp-row">' +
      '<div class="tp-field"><label class="tp-label">Geser X</label><div class="tp-numrow"><input class="tp-slider" type="range" min="-120" max="120" step="1" value="' + num(sh.x, 0) + '" data-shadow="x"><input class="tp-num" type="number" min="-120" max="120" step="1" value="' + num(sh.x, 0) + '" data-shadow="x"></div></div>' +
      '<div class="tp-field"><label class="tp-label">Geser Y</label><div class="tp-numrow"><input class="tp-slider" type="range" min="-120" max="120" step="1" value="' + num(sh.y, 10) + '" data-shadow="y"><input class="tp-num" type="number" min="-120" max="120" step="1" value="' + num(sh.y, 10) + '" data-shadow="y"></div></div>' +
      '</div>';
  }
  h += '</div>';
  return h;
}

function toolBlendHtml(l) {
  const cur = String(l.blend || 'source-over');
  let h = '<div class="tp-sec"><div class="tp-title"><span>Opasitas</span><span class="pill">' + Math.round(num(l.opacity, 100)) + '%</span></div>' +
    rangeField('Opasitas layer', 'opacity', num(l.opacity, 100), 0, 100, 1, { unit: '%', kf: true }) + '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Mode Blend</span><span class="pill ok">' + E(BLEND_LABEL.get(cur) || 'Normal') + '</span></div>';
  for (const g of BLEND_GROUPS) {
    const open = g.modes.includes(cur) || g === BLEND_GROUPS[0];
    h += '<details class="blend-group"' + (open ? ' open' : '') + '><summary class="blend-head"><span class="bh-arrow">◀</span><span>' + E(g.name) + '</span><span class="bh-r">' + E(g.desc) + '</span></summary><div class="blend-body"><div class="blend-grid">' +
      g.modes.map(m => '<button type="button" class="blend-card' + (cur === m ? ' on' : '') + '" data-set="blend" data-val="' + E(m) + '"><span class="blend-sw" data-bm="' + E(m) + '"></span><span>' + E(BLEND_LABEL.get(m) || m) + '</span></button>').join('') +
      '</div></div></details>';
  }
  h += '<div class="note" style="margin-top:4px">Mode blend bekerja saat layer digambar di atas layer lain (mis. <b>Screen</b> untuk cahaya, <b>Multiply</b> untuk bayangan).</div></div>';
  return h;
}

function toolTransformHtml(l) {
  const rot = num(l.rotation, 0);
  const maxT = Math.max(600, Math.ceil(totalDur() + 60));
  let h = '<div class="tp-sec"><div class="tp-title"><span>Pindah &amp; Transform</span><button type="button" class="btn small" data-act="reset-transform">Reset</button></div>' +
    '<div class="dial-wrap"><canvas id="rotDial" class="rot-dial" width="224" height="224" aria-label="Dial rotasi"></canvas>' +
    '<div class="dial-info"><div class="dial-big"><span id="dialRot">' + Math.round(rot) + '</span>°</div>' +
    '<div class="tp-chips"><button type="button" class="tp-chip" data-act="rot-step" data-val="-90">⟲ 90°</button><button type="button" class="tp-chip" data-act="rot-step" data-val="90">⟳ 90°</button><button type="button" class="tp-chip" data-act="rot-step" data-val="0">0°</button></div>' +
    '<div class="tp-chips"><button type="button" class="tp-chip' + (l.flipX ? ' on' : '') + '" data-act="flipx">⇋ Flip X</button><button type="button" class="tp-chip' + (l.flipY ? ' on' : '') + '" data-act="flipy">⇅ Flip Y</button></div>' +
    '</div></div>' +
    rangeField('Posisi X (%)', 'x', num(l.x, 50), -100, 200, 0.5, { kf: true, unit: '%' }) +
    rangeField('Posisi Y (%)', 'y', num(l.y, 50), -100, 200, 0.5, { kf: true, unit: '%' }) +
    rangeField('Skala (%)', 'scale', num(l.scale, 100), 1, 500, 1, { kf: true, unit: '%' }) +
    rangeField('Rotasi (°)', 'rotation', rot, -360, 360, 1, { kf: true, unit: '°' }) +
    '<div class="tp-chips" style="margin-bottom:4px"><button type="button" class="tp-chip" data-act="scale-step" data-val="50">50%</button><button type="button" class="tp-chip" data-act="scale-step" data-val="100">100%</button><button type="button" class="tp-chip" data-act="scale-step" data-val="150">150%</button><button type="button" class="tp-chip" data-act="scale-step" data-val="200">200%</button></div>' +
    '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Waktu &amp; Urutan Layer</span><span class="pill">playhead ' + fmtTime(S.time) + '</span></div>' +
    '<div class="tp-row">' + rangeField('Mulai (dtk)', 'start', num(l.start, 0), 0, maxT, 0.1) + rangeField('Selesai (dtk)', 'end', num(l.end, 5), 0.1, maxT, 0.1) + '</div>' +
    '<div class="tp-chips"><button type="button" class="tp-chip" data-act="start-here">⇤ Mulai di playhead</button><button type="button" class="tp-chip" data-act="end-here">Selesai di playhead ⇥</button></div>' +
    '<div class="tp-chips" style="margin-top:5px"><button type="button" class="tp-chip" data-act="up">▲ Naikkan urutan</button><button type="button" class="tp-chip" data-act="down">▼ Turunkan urutan</button></div>' +
    '</div>';
  return h;
}

/* ---------------- HTML tool lainnya ---------------- */
function toolShapeHtml(l) {
  const kind = SHAPE_NAMES[l.shape] ? l.shape : 'rect';
  let h = '<div class="tp-sec"><div class="tp-title"><span>Jenis Bentuk</span><span class="pill">' + E(SHAPE_NAMES[kind]) + '</span></div>' +
    '<div class="tp-chips">' + SHAPE_OPTIONS.map(op => '<button type="button" class="tp-chip shape-chip' + (op[0] === kind ? ' on' : '') + '" data-shape-pick="' + op[0] + '">' + shapeSvg(op[0]) + '<span>' + E(op[1]) + '</span></button>').join('') + '</div></div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Ukuran &amp; Sudut</span></div>' +
    rangeField('Lebar (%)', 'w', num(l.w, 36), 1, 200, 1, { unit: '%' }) +
    rangeField('Tinggi (%)', 'h', num(l.h, 14), 1, 200, 1, { unit: '%' }) +
    (kind === 'rect' ? rangeField('Sudut membulat', 'radius', num(l.radius, 24), 0, 500, 1, { unit: 'px' }) : '<div class="note">Sudut membulat hanya berlaku untuk bentuk Kotak.</div>') +
    '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Warna Bentuk</span></div>' +
    '<div class="tp-row">' +
      '<div class="tp-field"><label class="tp-label">Warna isi</label><input type="color" class="tp-color" data-k="fill" value="' + color6(l.fill, '#ff3b6d') + '"></div>' +
      '<div class="tp-field"><label class="tp-label">Warna garis tepi</label><input type="color" class="tp-color" data-k="stroke" value="' + color6(l.stroke, '#ffffff') + '"></div>' +
    '</div>' +
    rangeField('Tebal garis tepi', 'strokeWidth', num(l.strokeWidth, 0), 0, 40, 0.5, { unit: 'px' }) +
    (kind === 'line' ? '<div class="note">Untuk bentuk Garis, <b>Lebar</b> = panjang garis dan <b>Tinggi</b> = ketebalan.</div>' : '') +
    '</div>';
  return h;
}
function toolTextHtml(l) {
  const fonts = FONT_FAMILIES.slice();
  const curFont = String(l.fontFamily || fonts[0][0]);
  if (!fonts.some(f => f[0] === curFont) && curFont) fonts.unshift([curFont, 'Font kustom']);
  let h = '<div class="tp-sec"><div class="tp-title"><span>Isi Teks</span><span class="pill">' + E(l.name || 'Teks') + '</span></div>' +
    '<div class="tp-field"><textarea class="in" rows="3" data-k="text" maxlength="500" placeholder="Tulis teks…" aria-label="Isi teks">' + E(l.text || '') + '</textarea></div>' +
    '<div class="tp-chips" style="margin-bottom:6px"><button type="button" class="tp-chip" data-act="text-preset" data-val="title">Gaya Judul</button><button type="button" class="tp-chip" data-act="text-preset" data-val="subtitle">Gaya Subjudul</button><button type="button" class="tp-chip" data-act="text-preset" data-val="caption">Gaya Caption</button></div>' +
    selectRow('Font', 'fontFamily', curFont, fonts) +
    '<div class="tp-field"><div class="tp-label">Ketuk untuk memilih font (pratinjau langsung)</div><div class="font-list">' +
      fonts.map(f => '<button type="button" class="font-item' + (f[0] === curFont ? ' on' : '') + '" data-set="fontFamily" data-val="' + E(f[0]) + '"><span class="fi-prev" style="font-family:' + E(f[0]) + '">Abcdefg</span><span class="fi-name">' + E(f[1]) + '</span></button>').join('') +
    '</div></div>' +
    rangeField('Ukuran font', 'fontSize', num(l.fontSize, 96), 8, 400, 1, { unit: 'px' }) +
    '<div class="tp-field"><div class="tp-label">Ketebalan</div><div class="tp-chips">' + chipSet('fontWeight', String(l.fontWeight || '900'), [['400', 'Regular'], ['600', 'Semibold'], ['700', 'Bold'], ['800', 'Extra'], ['900', 'Black']]) + '</div></div>' +
    '<div class="tp-field"><div class="tp-label">Perataan</div><div class="tp-chips">' + chipSet('align', l.align || 'center', [['left', 'Kiri'], ['center', 'Tengah'], ['right', 'Kanan']]) + '</div></div>' +
    rangeField('Lebar kotak teks (%)', 'w', num(l.w, 86), 5, 200, 1, { unit: '%' }) +
    rangeField('Jarak antar huruf', 'letterSpacing', num(l.letterSpacing, 0), -10, 40, 0.5, { unit: 'px' }) +
    '</div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Warna &amp; Garis Tepi</span></div>' +
    '<div class="tp-row">' +
      '<div class="tp-field"><label class="tp-label">Warna teks</label><input type="color" class="tp-color" data-k="color" value="' + color6(l.color, '#ffffff') + '"></div>' +
      '<div class="tp-field"><label class="tp-label">Warna garis tepi</label><input type="color" class="tp-color" data-k="stroke" value="' + color6(l.stroke, '#000000') + '"></div>' +
    '</div>' +
    rangeField('Tebal garis tepi', 'strokeWidth', num(l.strokeWidth, 0), 0, 40, 0.5, { unit: 'px' }) +
    '<div class="tp-title" style="margin-top:6px"><span>Latar Teks</span><button type="button" class="btn small' + (l.textBg ? ' danger' : '') + '" data-act="textbg-toggle">' + (l.textBg ? 'Hapus latar' : 'Tambah latar') + '</button></div>' +
    (l.textBg
      ? '<div class="tp-row"><div class="tp-field"><label class="tp-label">Warna latar</label><input type="color" class="tp-color" data-k="textBg" value="' + color6(l.textBg, '#000000') + '"></div><div class="tp-field"><div class="note" style="padding-top:22px">Kotak latar mengikuti ukuran teks.</div></div></div>'
      : '<div class="note">Tambahkan kotak latar berwarna di belakang teks agar makin menonjol.</div>') +
    '</div>';
  return h;
}
function toolMediaHtml(l) {
  const isVideo = l.type === 'video', isAudio = l.type === 'audio';
  let h = '<div class="tp-sec"><div class="tp-title"><span>Media</span><span class="pill">' + E(l.type) + '</span></div>' +
    '<div class="note" style="margin-bottom:8px">File: <b>' + E(l.fileName || '-') + '</b>' + (l.mediaId ? '' : ' · <span style="color:#ffb86b">belum tertaut ke bin media</span>') + '</div>';
  if (!isAudio) {
    h += '<div class="tp-field"><div class="tp-label">Mode isi kanvas</div><div class="tp-chips">' + chipSet('fit', l.fit || 'cover', [['cover', 'Cover (penuhi)'], ['contain', 'Contain (utuh)']]) + '</div></div>' +
      rangeField('Lebar tampilan (%)', 'w', num(l.w, 100), 1, 300, 1, { unit: '%' }) +
      rangeField('Tinggi tampilan (%)', 'h', num(l.h, 100), 1, 300, 1, { unit: '%' });
  }
  if (isVideo || isAudio) {
    h += rangeField('Volume (%)', 'volume', num(l.volume, 100), 0, 100, 1, { unit: '%' }) +
      rangeField('Kecepatan (×)', 'speed', num(l.speed, 1), 0.1, 8, 0.05, { unit: '×' }) +
      rangeField('Potong awal (dtk)', 'trimStart', num(l.trimStart, 0), 0, 120, 0.1, { unit: 's' });
  }
  h += '<div class="note">Media video &amp; audio ikut direkam saat render. Posisi, skala, rotasi, dan waktu diatur di tool <b>Pindah &amp; Transform</b>.</div></div>';
  return h;
}
function toolAnimHtml(l) {
  let h = '<div class="tp-sec"><div class="tp-title"><span>Animasi Masuk</span><span class="pill">' + E((ANIMS.find(a => a.id === (l.anim || '')) || ANIMS[0]).name) + '</span></div>' +
    selectRow('Jenis animasi', 'anim', l.anim || '', ANIMS.map(a => [a.id, a.name])) +
    rangeField('Durasi animasi (dtk)', 'animDur', num(l.animDur, 0.7), 0.05, 5, 0.05, { unit: 's' }) +
    '<div class="note">Animasi berjalan di awal layer. Pilih <b>Tanpa animasi</b> bila tidak ingin ada gerakan pembuka.</div></div>';
  h += '<div class="tp-sec"><div class="tp-title"><span>Keyframe Kustom</span><button type="button" class="btn small" data-kfclear="*">Hapus semua</button></div>' +
    '<div class="note" style="margin-bottom:7px">Playhead sekarang: <b>' + fmtTime(S.time) + '</b> (' + fmtTc(S.time, S.project.fps) + '). Ketuk tombol <b>◆ KF</b> untuk menambah atau menghapus keyframe di waktu ini.</div>' +
    '<div class="tp-chips" style="margin-bottom:8px">' +
      [['x', 'Posisi X'], ['y', 'Posisi Y'], ['scale', 'Skala'], ['rotation', 'Rotasi'], ['opacity', 'Opasitas']].map(p => '<button type="button" class="kf-btn" data-kf="' + p[0] + '">◆ KF ' + p[1] + '</button>').join('') +
    '</div>';
  let has = false, listHtml = '';
  for (const prop of ['x', 'y', 'scale', 'rotation', 'opacity']) {
    const list = l.keyframes && Array.isArray(l.keyframes[prop]) ? l.keyframes[prop] : null;
    if (!list || !list.length) continue;
    has = true;
    listHtml += '<div class="kf-item"><span class="kfp">' + prop + '</span>' + list.map((k, i) => '<span class="kfv">' + round2(k.t) + 's → ' + round2(k.v) + '<button type="button" data-kfdel="' + prop + ':' + i + '" title="Hapus keyframe">✕</button></span>').join('') + '</div>';
  }
  h += has ? '<div class="kf-list">' + listHtml + '</div>' : '<div class="note">Belum ada keyframe kustom. Keyframe membuat layer bergerak atau berubah mulus antar titik waktu.</div>';
  h += '</div>';
  return h;
}

/* ---------------- render panel dock ---------------- */
function renderDockPanel() {
  const dp = $('#dockPanel'); if (!dp) return;
  const l = selLayer();
  if (!l || !S.tool || !TOOLS[S.tool] || !toolListFor(l).includes(S.tool)) {
    dp.classList.add('hidden'); dp.innerHTML = '';
    if (!l) hidePanelHead();
    return;
  }
  const def = TOOLS[S.tool];
  let body = '';
  if (S.tool === 'color') {
    if (S.pickLayer !== l.id) {
      const targets = colorTargets(l);
      if (targets.length && !targets.some(t => t[0] === S.colorTarget)) S.colorTarget = targets[0][0];
      if (targets.length) setPickFromColor(currentTargetColor(l));
      S.pickLayer = l.id;
    }
    body = toolColorHtml(l);
  }
  else if (S.tool === 'border') body = toolBorderHtml(l);
  else if (S.tool === 'blend') body = toolBlendHtml(l);
  else if (S.tool === 'transform') body = toolTransformHtml(l);
  else if (S.tool === 'shape') body = toolShapeHtml(l);
  else if (S.tool === 'text') body = toolTextHtml(l);
  else if (S.tool === 'media') body = toolMediaHtml(l);
  else if (S.tool === 'anim') body = toolAnimHtml(l);
  dp.classList.remove('hidden');
  dp.innerHTML = '<div class="dp-head">' +
      '<span class="dp-ico">' + ICONS[def.icon] + '</span>' +
      '<span class="dp-title-wrap"><span class="dp-title">' + E(def.name) + '</span><span class="dp-sub">' + E(sIcon(l) + ' ' + (l.name || l.type) + ' · ' + l.type) + '</span></span>' +
      '<span class="dp-actions">' +
        '<button class="icon-btn" type="button" data-act="dup" title="Duplikat layer">' + ICONS.copy + '</button>' +
        '<button class="icon-btn danger" type="button" data-act="del" title="Hapus layer">' + ICONS.trash + '</button>' +
        '<button class="icon-btn" type="button" data-panel-close title="Tutup panel">▾</button>' +
      '</span>' +
    '</div>' +
    '<div class="dp-body">' + body + '</div>';
  const pt = $('#panelTitle'); if (pt) pt.textContent = def.name;
  afterRenderPanel();
}
function afterRenderPanel() {
  if ($('#cpWheel')) { bindColorWheel(); }
  if ($('#rotDial')) { drawRotDial(); bindRotDial(); }
  const hex = $('#cpHex');
  if (hex) hex.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); hex.blur(); } });
}
function drawRotDial() {
  const cv = $('#rotDial'); if (!cv) return;
  const l = selLayer(); if (!l) return;
  const ctx = cv.getContext('2d'); const W = cv.width, H = cv.height, cx = W / 2, cy = H / 2, R = W / 2 - 18;
  ctx.clearRect(0, 0, W, H);
  ctx.beginPath(); ctx.arc(cx, cy, R, 0, Math.PI * 2); ctx.strokeStyle = 'rgba(255,255,255,.12)'; ctx.lineWidth = 6; ctx.stroke();
  const rot = num(l.rotation, 0);
  const a = (rot - 90) * Math.PI / 180;
  ctx.beginPath(); ctx.arc(cx, cy, R, -Math.PI / 2, a, rot < 0); ctx.strokeStyle = '#4b86ff'; ctx.lineWidth = 6; ctx.lineCap = 'round'; ctx.stroke();
  for (let d = 0; d < 360; d += 15) {
    const ang = (d - 90) * Math.PI / 180;
    const major = d % 45 === 0;
    const r1 = R - (major ? 12 : 6), r2 = R;
    ctx.beginPath(); ctx.moveTo(cx + Math.cos(ang) * r1, cy + Math.sin(ang) * r1); ctx.lineTo(cx + Math.cos(ang) * r2, cy + Math.sin(ang) * r2);
    ctx.strokeStyle = d % 90 === 0 ? 'rgba(255,255,255,.55)' : 'rgba(255,255,255,.22)'; ctx.lineWidth = major ? 3 : 2; ctx.stroke();
  }
  ctx.beginPath(); ctx.moveTo(cx - Math.cos(a) * 12, cy - Math.sin(a) * 12); ctx.lineTo(cx + Math.cos(a) * (R - 14), cy + Math.sin(a) * (R - 14));
  ctx.strokeStyle = '#eef1fb'; ctx.lineWidth = 4; ctx.lineCap = 'round'; ctx.stroke();
  ctx.beginPath(); ctx.arc(cx + Math.cos(a) * (R - 14), cy + Math.sin(a) * (R - 14), 13, 0, Math.PI * 2); ctx.fillStyle = '#4b86ff'; ctx.fill(); ctx.strokeStyle = '#fff'; ctx.lineWidth = 3; ctx.stroke();
  ctx.beginPath(); ctx.arc(cx, cy, 7, 0, Math.PI * 2); ctx.fillStyle = '#eef1fb'; ctx.fill();
  const rl = $('#dialRot'); if (rl) rl.textContent = String(Math.round(rot));
}
function bindRotDial() {
  const cv = $('#rotDial'); if (!cv) return;
  let dragging = false;
  const setFromEvent = e => {
    const l = selLayer(); if (!l) return;
    const r = cv.getBoundingClientRect();
    const x = e.clientX - r.left - r.width / 2, y = e.clientY - r.top - r.height / 2;
    let ang = Math.atan2(y, x) * 180 / Math.PI + 90;
    ang = ((ang % 360) + 360) % 360; if (ang > 180) ang -= 360;
    if (e.shiftKey) ang = Math.round(ang / 15) * 15;
    l.rotation = round2(ang);
    const root = $('#dockPanel');
    if (root) {
      $$('[data-k="rotation"]', root).forEach(el => { if (document.activeElement !== el) el.value = String(Math.round(ang)); });
      $$('[data-kv="rotation"]', root).forEach(el => { el.textContent = Math.round(ang) + '°'; });
    }
    const rl = $('#dialRot'); if (rl) rl.textContent = String(Math.round(ang));
    drawRotDial(); draw();
  };
  cv.addEventListener('pointerdown', e => { e.preventDefault(); dragging = true; try { cv.setPointerCapture(e.pointerId); } catch (err) { /* ignore */ } setFromEvent(e); });
  cv.addEventListener('pointermove', e => { if (dragging) setFromEvent(e); });
  const end = () => { if (!dragging) return; dragging = false; commit('Rotasi'); schedulePersistRecent(); };
  cv.addEventListener('pointerup', end); cv.addEventListener('pointercancel', end);
}

/* ---------------- event panel dock ---------------- */
function toggleKeyframe(layer, prop) {
  if (!layer || !['x', 'y', 'scale', 'rotation', 'opacity'].includes(prop)) return;
  const len = Math.max(0.05, num(layer.end, 5) - num(layer.start, 0));
  const lt = Math.round(clamp(S.time - num(layer.start, 0), 0, len) * 100) / 100;
  const cur = layerProps(layer, lt);
  layer.keyframes = layer.keyframes || {};
  const list = Array.isArray(layer.keyframes[prop]) ? layer.keyframes[prop] : (layer.keyframes[prop] = []);
  const i = list.findIndex(k => Math.abs(num(k.t) - lt) < 0.06);
  if (i >= 0) { list.splice(i, 1); toast('Keyframe ' + prop + ' di ' + lt + ' dtk dihapus'); }
  else {
    const v = round2(cur[prop]);
    list.push({ t: lt, v, easing: 'easeInOut' }); list.sort((a, b) => a.t - b.t);
    toast('Keyframe ' + prop + ' = ' + v + ' ditambahkan di ' + lt + ' dtk', 'ok');
  }
  if (!list.length) delete layer.keyframes[prop];
  commit('Keyframe ' + prop);
  refreshAll();
}
function handlePanelAct(act, el, l) {
  if (!act) return;
  if (act === 'dup') { if (l) duplicateLayer(l.id); return; }
  if (act === 'del') { if (l) deleteLayer(l.id); return; }
  if (!l) return;
  if (act === 'up') { moveLayerOrder(l.id, 1); return; }
  if (act === 'down') { moveLayerOrder(l.id, -1); return; }
  if (act === 'reset-filter') { l.filter = {}; commit('Reset filter'); refreshAll(); toast('Filter warna direset'); return; }
  if (act === 'filter-preset') {
    const p = FILTER_PRESETS.find(x => x.id === el.getAttribute('data-val')); if (!p) return;
    l.filter = Object.assign({}, l.filter, p.filter);
    commit('Preset warna ' + p.name); refreshAll(); toast('Filter warna "' + p.name + '" diterapkan', 'ok'); return;
  }
  if (act === 'shadow-toggle') {
    if (l.shadow) { l.shadow = null; toast('Bayangan dimatikan'); }
    else { l.shadow = { x: 0, y: 10, blur: 18, color: '#000000b3' }; toast('Bayangan diaktifkan', 'ok'); }
    commit('Bayangan'); refreshAll(); return;
  }
  if (act === 'eyedropper') { pickWithEyedropper(); return; }
  if (act === 'flipx') { l.flipX = !l.flipX; commit('Flip X'); refreshAll(); return; }
  if (act === 'flipy') { l.flipY = !l.flipY; commit('Flip Y'); refreshAll(); return; }
  if (act === 'rot-step') { const v = num(el.getAttribute('data-val'), 0); l.rotation = round2(v === 0 ? 0 : num(l.rotation, 0) + v); commit('Rotasi'); refreshAll(); return; }
  if (act === 'scale-step') { l.scale = clamp(num(el.getAttribute('data-val'), 100), 1, 500); commit('Skala'); refreshAll(); return; }
  if (act === 'reset-transform') { l.rotation = 0; l.scale = 100; l.flipX = false; l.flipY = false; l.x = 50; l.y = 50; commit('Reset transform'); refreshAll(); return; }
  if (act === 'start-here') { l.start = round2(clamp(S.time, 0, 36000)); if (num(l.end, 0) < l.start + 0.2) l.end = round2(l.start + 0.2); commit('Mulai layer'); refreshAll(); return; }
  if (act === 'end-here') { l.end = round2(Math.max(num(l.start, 0) + 0.2, S.time)); commit('Selesai layer'); refreshAll(); return; }
  if (act === 'textbg-toggle') { if (l.type === 'text') { l.textBg = l.textBg ? '' : '#000000cc'; commit('Latar teks'); refreshAll(); } return; }
  if (act === 'text-preset') {
    if (l.type !== 'text') return;
    const v = el.getAttribute('data-val');
    if (v === 'title') { l.fontSize = 110; l.fontWeight = '900'; l.stroke = '#000000'; l.strokeWidth = 7; l.textBg = ''; l.w = 88; }
    else if (v === 'subtitle') { l.fontSize = 56; l.fontWeight = '700'; l.stroke = '#000000'; l.strokeWidth = 4; l.textBg = ''; l.w = 78; }
    else if (v === 'caption') { l.fontSize = 42; l.fontWeight = '600'; l.stroke = ''; l.strokeWidth = 0; l.textBg = '#000000cc'; l.w = 86; }
    else return;
    commit('Gaya teks'); refreshAll(); return;
  }
}
function onPanelEvent(e) {
  const t = e.target; if (!t || !t.closest) return;
  const root = $('#dockPanel'); if (!root) return;
  const l = selLayer();
  const actEl = t.closest('[data-act]');
  if (actEl && e.type === 'click') { handlePanelAct(actEl.getAttribute('data-act'), actEl, l); return; }
  if (t.closest('[data-panel-close]') && e.type === 'click') { closeTool(); return; }
  const seg = t.closest('[data-seg]');
  if (seg && e.type === 'click') {
    if (!l) return;
    S.colorTarget = seg.getAttribute('data-seg');
    setPickFromColor(currentTargetColor(l));
    renderDockPanel();
    return;
  }
  const sw = t.closest('[data-color-pick]');
  if (sw && e.type === 'click') {
    if (!l) return;
    setPickFromColor(sw.getAttribute('data-color-pick'));
    applyPickToLayer(); commit('Ubah warna'); renderDockPanel(); schedulePersistRecent();
    return;
  }
  const shp = t.closest('[data-shape-pick]');
  if (shp && e.type === 'click') {
    if (!l || l.type !== 'shape') return;
    l.shape = SHAPE_NAMES[shp.getAttribute('data-shape-pick')] ? shp.getAttribute('data-shape-pick') : 'rect';
    commit('Ganti bentuk'); draw(); renderDockPanel(); updateLayerLabels(l); schedulePersistRecent();
    return;
  }
  const setBtn = t.closest('button[data-set]');
  if (setBtn && e.type === 'click') { applyLayerSet(l, setBtn.getAttribute('data-set'), setBtn.getAttribute('data-val')); return; }
  const kfEl = t.closest('[data-kf]');
  if (kfEl && e.type === 'click') { if (l) toggleKeyframe(l, kfEl.getAttribute('data-kf')); return; }
  const kfClear = t.closest('[data-kfclear]');
  if (kfClear && e.type === 'click') {
    if (!l) return;
    const k = kfClear.getAttribute('data-kfclear');
    if (k === '*') l.keyframes = {}; else if (l.keyframes) delete l.keyframes[k];
    commit('Hapus keyframe'); refreshAll(); return;
  }
  const kfDel = t.closest('[data-kfdel]');
  if (kfDel && e.type === 'click') {
    if (!l) return;
    const parts = String(kfDel.getAttribute('data-kfdel')).split(':');
    const list = l.keyframes && l.keyframes[parts[0]];
    if (Array.isArray(list)) { list.splice(+parts[1], 1); if (!list.length) delete l.keyframes[parts[0]]; }
    commit('Hapus keyframe'); refreshAll(); return;
  }
  if (t.tagName === 'SELECT' && t.hasAttribute('data-set')) { applyLayerSet(l, t.getAttribute('data-set'), t.value); return; }
  if (t.tagName === 'INPUT' && t.type === 'color' && t.hasAttribute('data-k')) {
    if (!l) return;
    const key = t.getAttribute('data-k');
    if (key === 'textBg') l.textBg = color6(t.value, '#000000') + 'cc';
    else if (isColor(t.value)) l[key] = String(t.value).slice(0, 9);
    draw();
    if (e.type === 'change') { commit('Ubah warna'); refreshAll(); schedulePersistRecent(); }
    return;
  }
  if (t.hasAttribute && t.hasAttribute('data-shadow')) {
    if (!l) return;
    const k = t.getAttribute('data-shadow');
    l.shadow = l.shadow || { x: 0, y: 10, blur: 18, color: '#000000b3' };
    l.shadow[k] = clamp(num(t.value, 0), k === 'blur' ? 0 : -120, 120);
    syncShadowInputs(root, k, l.shadow[k], t);
    draw();
    if (e.type === 'change') { commit('Ubah bayangan'); schedulePersistRecent(); }
    return;
  }
  if (t.hasAttribute && t.hasAttribute('data-shadowcolor')) {
    if (!l) return;
    l.shadow = l.shadow || { x: 0, y: 10, blur: 18, color: '#000000b3' };
    l.shadow.color = color6(t.value, '#000000') + 'cc';
    draw();
    if (e.type === 'change') { commit('Ubah bayangan'); schedulePersistRecent(); }
    return;
  }
  if (t.hasAttribute && t.hasAttribute('data-cp')) {
    if (!l) return;
    const k = t.getAttribute('data-cp');
    if (k === 'hex') {
      const s = String(t.value || '').trim().replace(/^#/, '');
      if (/^[0-9a-fA-F]{6}$/.test(s) || /^[0-9a-fA-F]{8}$/.test(s)) {
        const c = parseColor('#' + s); if (!c) return;
        const hsv = rgbToHsv(c.r, c.g, c.b);
        S.pick.h = hsv.h; S.pick.s = hsv.s; S.pick.v = hsv.v;
        if (s.length === 8) S.pick.a = c.a;
        applyPickToLayer();
        if (e.type === 'change') { commit('Ubah warna'); schedulePersistRecent(); }
      }
      return;
    }
    if (!['h', 's', 'v', 'a'].includes(k)) return;
    S.pick[k] = clamp(num(t.value, 0), 0, k === 'h' ? 360 : 100);
    applyPickToLayer();
    if (e.type === 'change') { commit('Ubah warna'); schedulePersistRecent(); }
    return;
  }
  if (t.hasAttribute && t.hasAttribute('data-fk')) {
    if (!l) return;
    const key = t.getAttribute('data-fk'); const fd = FILTER_DEFS.find(f => f.key === key); if (!fd) return;
    const v = clamp(num(t.value, fd.def), fd.min, fd.max);
    l.filter = l.filter || {}; l.filter[key] = v;
    const span = root.querySelector('[data-fv="' + key + '"]'); if (span) span.textContent = v + (fd.unit || '');
    draw();
    if (e.type === 'change') { commit('Filter warna'); schedulePersistRecent(); }
    return;
  }
  if (!t.hasAttribute || !t.hasAttribute('data-k')) return;
  const key = t.getAttribute('data-k');
  const isInput = e.type === 'input';
  if (!l) return;
  if (key === 'text') {
    l.text = String(t.value || '').slice(0, 500);
    updateLayerLabels(l); draw();
    if (!isInput) { commit('Ubah teks'); schedulePersistRecent(); }
    return;
  }
  const numKeys = {
    x: [-200, 300], y: [-200, 300], scale: [1, 2000], rotation: [-7200, 7200], opacity: [0, 100], animDur: [0.05, 60],
    start: [0, 36000], end: [0, 36000], trimStart: [0, 36000], speed: [0.1, 16], volume: [0, 100],
    fontSize: [8, 600], strokeWidth: [0, 60], w: [1, 1000], h: [1, 1000], radius: [0, 1000], letterSpacing: [-30, 80]
  };
  if (numKeys[key]) {
    const mn = numKeys[key][0], mx = numKeys[key][1];
    const v = clamp(num(t.value, mn), mn, mx);
    if (key === 'start') {
      l.start = round2(v);
      if (num(l.end, 0) < l.start + 0.2) { l.end = round2(l.start + 0.2); syncSiblingInputs(root, 'end', l.end, null); }
    } else if (key === 'end') {
      l.end = round2(Math.max(num(l.start, 0) + 0.2, v));
    } else {
      l[key] = round2(v);
    }
    syncSiblingInputs(root, key, key === 'start' || key === 'end' ? l[key] : l[key], t);
    draw();
    if (isInput) { updateTimeUI(); }
    else { commit('Ubah ' + key); schedulePersistRecent(); if (key === 'start' || key === 'end') renderTimeline(); }
    return;
  }
}

/* ---------------- browser efek global ---------------- */
const FX_CATS = [
  { id: 'all', name: 'Semua' }, { id: 'cinematic', name: 'Sinematik' }, { id: 'color', name: 'Warna' },
  { id: 'distortion', name: 'Distorsi' }, { id: 'light', name: 'Cahaya' }, { id: 'particles', name: 'Partikel' }, { id: 'camera', name: 'Kamera' }
];
const FX_META = {
  vignette: { cats: ['cinematic', 'color'], desc: 'Gelap di sudut, fokus ke tengah', kw: 'sinematik gelap frame' },
  grain: { cats: ['cinematic'], desc: 'Butiran film analog halus', kw: 'film analog texture noise' },
  glitch: { cats: ['distortion', 'color'], desc: 'Gangguan digital & geser acak', kw: 'rusak error digital' },
  rgb: { cats: ['distortion', 'color'], desc: 'Pemisahan warna RGB', kw: 'chromatic aberration rgb split' },
  flash: { cats: ['light'], desc: 'Kilatan cahaya putih', kw: 'kilat strobo putih' },
  lightleak: { cats: ['light', 'cinematic'], desc: 'Kebocoran cahaya hangat', kw: 'leak jingga analog' },
  scanline: { cats: ['distortion', 'cinematic'], desc: 'Garis CRT layar lama', kw: 'tv crt retro garis' },
  snow: { cats: ['particles'], desc: 'Partikel salju turun', kw: 'salju musim dingin partikel' },
  bokeh: { cats: ['particles', 'light'], desc: 'Bulatan cahaya lembut', kw: 'bulat cahaya blur lampu' },
  shake: { cats: ['camera'], desc: 'Goyangan kamera dinamis', kw: 'kamera goyang handheld' }
};
function renderFx() {
  const root = $('#tab-fx'); if (!root) return;
  const effects = Array.isArray(S.project.effects) ? S.project.effects : (S.project.effects = []);
  const q = String(S.fxQuery || '').trim().toLowerCase();
  const cats = FX_CATS.map(c => '<button type="button" class="fx-cat' + ((S.fxCat || 'all') === c.id ? ' on' : '') + '" data-fxcat="' + c.id + '">' + E(c.name) + '</button>').join('');
  const list = EFFECT_TYPES.filter(e => {
    const meta = FX_META[e.id] || {};
    if ((S.fxCat || 'all') !== 'all' && !(meta.cats || []).includes(S.fxCat)) return false;
    if (q && !((e.name + ' ' + e.id + ' ' + (meta.desc || '') + ' ' + (meta.kw || '')).toLowerCase().includes(q))) return false;
    return true;
  });
  const installed = new Set(effects.map(x => x && x.type));
  const catName = (FX_CATS.find(c => c.id === (S.fxCat || 'all')) || {}).name || 'Semua';
  let h = '<div class="fx-sec-title"><span>' + (S.fxCat && S.fxCat !== 'all' ? 'Kategori ' : '') + E(catName) + (q ? ' · "' + E(S.fxQuery) + '"' : '') + '</span><span class="pill">' + list.length + ' efek</span></div>';
  if (!list.length) h += '<div class="empty-hint">Tidak ada efek yang cocok dengan pencarian "' + E(S.fxQuery || '') + '". Coba kata kunci lain atau pilih kategori Semua.</div>';
  else h += '<div class="fx-grid">' + list.map(e => {
    const meta = FX_META[e.id] || {};
    const on = installed.has(e.id);
    return '<button type="button" class="fx-card' + (on ? ' on' : '') + '" data-fxcard="' + e.id + '" title="' + E(meta.desc || e.name) + '">' +
      '<span class="fx-ic">' + e.icon + '</span><span class="fx-txt"><span class="fx-name">' + E(e.name) + '</span><span class="fx-desc">' + E(meta.desc || '') + '</span></span><span class="fx-plus">' + (on ? '✓' : '＋') + '</span></button>';
  }).join('') + '</div>';
  h += '<div class="fx-sec-title"><span>Efek Terpasang (Global)</span><span class="pill' + (effects.length ? ' ok' : '') + '">' + effects.length + ' aktif</span></div>';
  if (!effects.length) h += '<div class="note">Belum ada efek global. Ketuk kartu efek di atas untuk memasangnya ke seluruh kanvas.</div>';
  effects.forEach((ef, i) => {
    const def = EFFECT_TYPES.find(x => x.id === ef.type);
    h += '<div class="fx-item">' +
      '<span class="fx-ic" style="width:30px;height:30px;border-radius:9px;font-size:14px;flex:none">' + ((def && def.icon) || '✦') + '</span>' +
      '<span class="fx-iname">' + E(def ? def.name : ef.type) + '</span>' +
      '<span class="fx-ival" data-efv="' + i + '">intensitas ' + round2(ef.intensity) + '</span>' +
      '<button type="button" class="fx-remove" data-fxremove="' + i + '" title="Hapus efek">✕</button>' +
      '<input type="range" min="0" max="1" step="0.01" value="' + num(ef.intensity, 0.5) + '" data-ef="' + i + '" data-efk="intensity" aria-label="Intensitas efek">' +
      '<div class="fx-range"><span>Mulai</span><input type="number" min="0" max="36000" step="0.1" value="' + round2(ef.start) + '" data-ef="' + i + '" data-efk="start"><span>Selesai</span><input type="number" min="0.1" max="36000" step="0.1" value="' + round2(ef.end) + '" data-ef="' + i + '" data-efk="end"><span>dtk</span></div>' +
      '</div>';
  });
  h += '<div class="fx-sec-title" style="margin-top:12px"><span>Kategori Efek</span></div><div class="fx-cats" role="tablist">' + cats + '</div>';
  h += '<div class="note" style="margin-top:8px">Durasi proyek saat ini <b>' + round2(totalDur()) + ' dtk</b>. Efek global berlaku untuk seluruh kanvas; atur rentang waktunya di atas. Efek yang dipasang lewat AI juga tampil di sini.</div>';
  root.innerHTML = h;
}
function addGlobalEffect(type) {
  if (!type) return;
  const effects = S.project.effects || (S.project.effects = []);
  const total = totalDur();
  const def = EFFECT_TYPES.find(x => x.id === type);
  const dup = effects.find(x => x.type === type && Math.abs(num(x.start, 0)) < 0.05 && Math.abs(num(x.end, total) - total) < 0.05);
  if (dup) { dup.intensity = clamp(num(dup.intensity, 0.5) + 0.15, 0, 1); toast('Efek ' + (def ? def.name : type) + ' sudah ada — intensitas dinaikkan.'); }
  else { effects.push({ id: uid('ef'), type, start: 0, end: total, intensity: 0.5 }); toast('Efek ' + (def ? def.name : type) + ' ditambahkan', 'ok'); }
  commit('Tambah efek'); refreshAll(); schedulePersistRecent();
}
function onFxEvent(e) {
  const t = e.target; if (!t || !t.closest) return;
  const effects = S.project.effects || (S.project.effects = []);
  if (e.type === 'click') {
    const cat = t.closest('[data-fxcat]');
    if (cat) { S.fxCat = cat.getAttribute('data-fxcat') || 'all'; renderFx(); return; }
    const card = t.closest('[data-fxcard]') || t.closest('[data-fx]');
    if (card) { addGlobalEffect(card.getAttribute('data-fxcard') || card.getAttribute('data-fx')); return; }
    const rem = t.closest('[data-fxremove]');
    if (rem) {
      const idx = +rem.getAttribute('data-fxremove');
      if (effects[idx]) { const nm = effects[idx].type; effects.splice(idx, 1); commit('Hapus efek'); refreshAll(); schedulePersistRecent(); toast('Efek ' + nm + ' dihapus'); }
      return;
    }
    return;
  }
  if (t.hasAttribute && t.hasAttribute('data-ef')) {
    const idx = +t.getAttribute('data-ef'), k = t.getAttribute('data-efk');
    const ef = effects[idx]; if (!ef) return;
    if (k === 'intensity') {
      ef.intensity = clamp(num(t.value, 0.5), 0, 1);
      const span = $('#tab-fx [data-efv="' + idx + '"]'); if (span) span.textContent = 'intensitas ' + round2(ef.intensity);
      draw();
      if (e.type === 'change') { commit('Intensitas efek'); schedulePersistRecent(); }
    } else if (k === 'start') {
      ef.start = clamp(num(t.value, 0), 0, 36000);
      if (num(ef.end, 0) <= ef.start) ef.end = round2(ef.start + 0.2);
      draw(); if (e.type === 'change') { commit('Rentang efek'); refreshAll(); }
    } else if (k === 'end') {
      ef.end = Math.max(num(ef.start, 0) + 0.2, clamp(num(t.value, 0), 0, 36000));
      draw(); if (e.type === 'change') { commit('Rentang efek'); refreshAll(); }
    }
  }
}

/* ---------------- sheet tambah layer: pane tiap tab ---------------- */
function renderAddPane(tab) {
  if (tab && ['shape', 'media', 'audio', 'obj', 'tpl', 'free'].includes(tab)) S.addTab = tab;
  const cur = S.addTab || 'shape';
  $$('#addTabs .add-tab').forEach(b => b.classList.toggle('on', b.getAttribute('data-addtab') === cur));
  ['shape', 'media', 'audio', 'obj', 'tpl', 'free'].forEach(n => { const p = $('#addPane-' + n); if (p) p.classList.toggle('hidden', n !== cur); });
  if (cur === 'shape') {
    const pane = $('#addPane-shape');
    if (pane) pane.innerHTML = '<div class="fx-sec-title"><span>Bentuk Dasar</span><span class="pill">' + SHAPE_OPTIONS.length + ' bentuk</span></div>' +
      '<div class="shape-grid">' + SHAPE_OPTIONS.map(op => '<button type="button" class="shape-card" data-add-shape="' + op[0] + '" title="Tambah ' + E(op[1]) + '"><span class="sc-ic">' + shapeSvg(op[0]) + '</span><span>' + E(op[1]) + '</span></button>').join('') + '</div>' +
      '<div class="note" style="margin-top:10px">Ketuk bentuk untuk menambahkannya di playhead saat ini. Warna, ukuran, radius, dan sudut diatur dari tool <b>Edit Bentuk</b> / <b>Batas &amp; Bayangan</b>.</div>';
  } else if (cur === 'media') {
    renderMedia();
  } else if (cur === 'audio') {
    const pane = $('#addPane-audio');
    if (pane) {
      const audios = S.media.filter(m => m.type === 'audio');
      pane.innerHTML = '<div class="fx-sec-title"><span>Audio</span><span class="pill">musik &amp; suara</span></div>' +
        '<button type="button" class="btn primary big" data-add-audio-import>＋ Impor File Audio (MP3 / WAV / M4A)</button>' +
        '<div class="note" style="margin-top:10px">File audio ditambahkan ke bin media lalu otomatis menjadi layer audio di timeline. Volume, kecepatan &amp; potong awal diatur di tool <b>Media</b>. Audio ikut direkam saat render.</div>' +
        (audios.length ? '<div class="fx-sec-title" style="margin-top:12px"><span>Audio di bin</span></div><div class="media-bin">' +
          audios.map(m => '<div class="media-card" data-mid="' + E(m.id) + '" title="Ketuk untuk menambah ke timeline"><div style="display:grid;place-items:center;height:100%;font-size:26px">🎵</div><span class="k">audio</span><span class="nm">' + E(m.name) + '</span></div>').join('') + '</div>' : '');
    }
  } else if (cur === 'obj') {
    const pane = $('#addPane-obj');
    if (pane) pane.innerHTML = '<div class="fx-sec-title"><span>Objek &amp; Elemen</span><span class="pill">' + OBJ_PRESETS.length + ' siap pakai</span></div>' +
      '<div class="obj-grid">' + OBJ_PRESETS.map(o => '<button type="button" class="obj-card" data-add-obj="' + o.id + '" title="' + E(o.desc) + '"><span class="obj-ic">' + o.icon + '</span><b>' + E(o.name) + '</b><small>' + E(o.desc) + '</small></button>').join('') + '</div>' +
      '<div class="note" style="margin-top:10px">Objek berupa layer teks &amp; bentuk siap pakai — bisa diubah warna, ukuran, posisi, dan animasinya.</div>';
  } else if (cur === 'tpl') {
    const pane = $('#addPane-tpl');
    if (pane) pane.innerHTML = '<div class="fx-sec-title"><span>Templat Siap Pakai</span><span class="pill">' + TEMPLATES.length + ' templat</span></div>' +
      '<div class="obj-grid">' + TEMPLATES.map(t => '<button type="button" class="obj-card" data-add-tpl="' + E(t.id) + '" title="' + E(t.desc) + '"><span class="obj-ic" style="background:' + E(t.grad) + '">' + t.icon + '</span><b>' + E(t.name) + '</b><small>' + E(t.desc) + ' · ' + t.w + '×' + t.h + '</small></button>').join('') + '</div>' +
      '<div class="note" style="margin-top:10px">Templat ditambahkan sebagai layer baru ke proyek saat ini. Untuk memulai proyek baru dengan templat, pilih dari beranda.</div>';
  }
}

/* ---------------- pengaturan proyek ---------------- */
function renderSettings() {
  const root = $('#settingsBody'); if (!root) return;
  if (!root.firstElementChild) {
    root.innerHTML =
      '<div class="set-sec"><div class="set-title">Proyek</div>' +
        '<div class="set-row"><span>Nama proyek</span><input class="in" id="setProjName" type="text" maxlength="80" autocomplete="off" aria-label="Nama proyek"></div>' +
        '<div class="set-row"><span>Durasi proyek (dtk)</span><input class="in" id="durIn" type="number" min="1" max="600" step="0.5" aria-label="Durasi proyek"></div>' +
        '<div class="set-row"><span>Lebar (px)</span><input class="in" id="setW" type="number" min="16" max="7680" step="2" aria-label="Lebar kanvas"></div>' +
        '<div class="set-row"><span>Tinggi (px)</span><input class="in" id="setH" type="number" min="16" max="7680" step="2" aria-label="Tinggi kanvas"></div>' +
        '<div class="set-row"><span>Frame rate (fps)</span><input class="in" id="setFps" type="number" min="1" max="120" step="1" aria-label="Frame rate"></div>' +
        '<div class="set-row"><span>Warna latar</span><input type="color" id="setBg" class="tp-color" style="width:64px;height:36px" aria-label="Warna latar"></div>' +
        '<div class="note set-note">Durasi menentukan panjang render. Layer yang lebih panjang dari durasi proyek tetap dihitung sampai ujung layer.</div>' +
      '</div>' +
      '<div class="set-sec"><div class="set-title">Aksi Cepat</div>' +
        '<div class="btn-row"><button class="btn primary" type="button" data-sheet="sheetNewProject">＋ Proyek Baru</button><button class="btn" type="button" data-sheet="sheetTutorial">◎ Tutorial</button><button class="btn" type="button" data-tab="ai">✦ AI Edit</button></div>' +
        '<div class="btn-row"><button class="btn small" type="button" data-sheet="sheetLayers">▤ Daftar Layer</button><button class="btn small" type="button" data-sheet="sheetEffects">✦ Browser Efek</button><button class="btn small" type="button" data-sheet="sheetExport">⇪ Ekspor</button></div>' +
        '<div class="note">Spasi = putar/jeda · ← → = geser 1 dtk · Delete = hapus layer · Ctrl+D = duplikat · Ctrl+Z / Ctrl+Y = undo / redo · Ctrl+Enter di kotak AI = jalankan edit.</div>' +
      '</div>' +
      '<div class="set-sec"><div class="set-title">Server &amp; AI</div><div class="note" id="setServerInfo">Membaca status server…</div></div>';
  }
  syncSettingsUI();
}
function syncSettingsUI() {
  const p = S.project;
  const set = (id, v) => { const el = $('#' + id); if (el && document.activeElement !== el) el.value = String(v); };
  set('setProjName', p.name || '');
  set('durIn', p.duration);
  set('setW', p.width); set('setH', p.height); set('setFps', p.fps);
  const bg = $('#setBg'); if (bg && document.activeElement !== bg) bg.value = color6(p.background, '#000000');
  const info = $('#setServerInfo');
  if (info) {
    const st = S.status;
    info.innerHTML = st
      ? 'Server ChatNUS terhubung · <b>' + (Array.isArray(st.presets) ? st.presets.length : 0) + ' preset</b> · engine XML Rust native: <b>' + (st.native && st.native.available ? 'tersedia' : 'belum dibangun (pakai TypeScript)') + '</b> · combo: <b>' + E((st.combos && st.combos.length) ? st.combos.join(', ') : 'belum ada') + '</b><br>Mode AI: combo ChatNUS lewat server <b>/api/alight/ai</b> · cadangan: perencana lokal di browser.'
      : 'Membaca status server…';
  }
}
function onSettingsEvent(e) {
  const t = e.target; if (!t || !t.id) return;
  const p = S.project;
  if (t.id === 'durIn') {
    if (e.type !== 'change') return;
    const v = round2(clamp(num(t.value, 10), 1, 600));
    if (v === p.duration && String(t.value) === String(v)) { t.value = String(v); return; }
    p.duration = v; t.value = String(v);
    commit('Durasi proyek'); refreshAll(); requestResize(); resizeStage(); schedulePersistRecent();
    toast('Durasi proyek: ' + v + ' dtk', 'ok');
  } else if (t.id === 'setProjName') {
    if (e.type !== 'change' && e.type !== 'input') return;
    p.name = String(t.value || '').slice(0, 80) || 'Proyek Alight Motion';
    const pn = $('#projName'); if (pn && pn !== t) pn.value = p.name;
    if (e.type === 'change') { commit('Nama proyek'); refreshAll(); schedulePersistRecent(); }
  } else if (t.id === 'setW' || t.id === 'setH' || t.id === 'setFps') {
    if (e.type !== 'change') return;
    const key = t.id === 'setW' ? 'width' : t.id === 'setH' ? 'height' : 'fps';
    const lim = key === 'fps' ? [1, 120] : [16, 7680];
    const v = clamp(Math.round(num(t.value, p[key])), lim[0], lim[1]);
    p[key] = v; t.value = String(v);
    commit('Ubah ' + key); refreshAll(); resizeStage(); schedulePersistRecent();
  } else if (t.id === 'setBg') {
    if (e.type !== 'change' && e.type !== 'input') return;
    if (isColor(t.value)) { p.background = String(t.value).slice(0, 9); draw(); if (e.type === 'change') { commit('Warna latar'); schedulePersistRecent(); } }
  }
}

/* ---------------- undo/redo: pulihkan snapshot ---------------- */
function restoreSnapshot(snap, opts = {}) {
  let p;
  try { p = typeof snap === 'string' ? JSON.parse(snap) : snap; } catch (e) { p = null; }
  if (!p || typeof p !== 'object') { toast('Snapshot riwayat tidak valid', 'err'); return; }
  pause();
  for (const l of S.project.layers) releaseLayerRuntime(l);
  for (const k of Object.keys(S.runtime)) delete S.runtime[k];
  S.project.name = String(p.name || 'Proyek Alight Motion').slice(0, 80);
  S.project.width = clamp(Math.round(num(p.width, 1080)), 16, 7680);
  S.project.height = clamp(Math.round(num(p.height, 1920)), 16, 7680);
  S.project.fps = clamp(Math.round(num(p.fps, 30)), 1, 120);
  S.project.duration = clamp(num(p.duration, 10), 1, 600);
  S.project.background = isColor(p.background) ? p.background : '#000000';
  S.project.layers = (Array.isArray(p.layers) ? p.layers : []).filter(l => l && typeof l === 'object').map(normalizeLayer);
  S.project.effects = (Array.isArray(p.effects) ? p.effects : []).filter(x => x && typeof x === 'object').map(x => ({
    id: x.id || uid('ef'), type: String(x.type || 'vignette'), start: clamp(num(x.start, 0), 0, 36000),
    end: Math.max(0.2, clamp(num(x.end, S.project.duration), 0, 36000)), intensity: clamp(num(x.intensity, 0.5), 0, 1)
  }));
  for (const l of S.project.layers) relinkMedia(l);
  if (S.sel && !findLayer(S.sel)) S.sel = null;
  if (!S.sel) S.tool = null;
  S.time = clamp(S.time, 0, Math.max(0, totalDur() - 0.01));
  if (!opts.silent) { refreshAll(); resizeStage(); }
  return true;
}

/* ---------------- tab sheet, XML, hasil, log AI ---------------- */
function switchTab(name) {
  S.tab = name;
  if (name === 'ai') { openSheet('sheetAi'); return; }
  if (name === 'out') { openSheet('sheetExport'); return; }
  if (name === 'fx') { openSheet('sheetEffects'); return; }
  if (name === 'layers') { openSheet('sheetLayers'); return; }
  if (name === 'add') { openSheet('sheetAdd'); return; }
  if (name === 'settings') { openSheet('sheetSettings'); return; }
  if (name === 'new') { openSheet('sheetNewProject'); return; }
  if (name === 'tutorial') { openSheet('sheetTutorial'); return; }
  if (name === 'props') { if (S.sel) { const l = selLayer(); if (l) openTool(toolListFor(l)[0] || 'transform'); } return; }
  closeSheet();
}

function renderXmlUI() {
  const x = S.xml;
  const prev = $('#xmlPreview'), pill = $('#xmlPill'), meta = $('#xmlMeta');
  if (!x) {
    if (prev) prev.textContent = 'Belum ada XML. Ketuk "Buat XML" atau "XML 5MB".';
    if (pill) { pill.textContent = '—'; pill.className = 'pill'; }
    if (meta) meta.innerHTML = '';
    return;
  }
  if (prev) prev.textContent = x.xml.length > 60000 ? (x.xml.slice(0, 60000) + '\n… (pratinjau dipotong; salin/unduh tetap lengkap)') : x.xml;
  if (pill) { pill.textContent = String(x.preset && x.preset.id ? x.preset.id : 'XML').toUpperCase(); pill.className = 'pill ok'; }
  const st = x.stats || {};
  let m = 'File: <b>' + E(x.filename) + '</b> · engine <b>' + E(x.source) + '</b> · ukuran ' + fmtBytes(x.xml.length) + '<br>' +
    'Preset <b>' + E(x.preset ? x.preset.name : '-') + '</b> · ' + (st.width || '-') + '×' + (st.height || '-') + ' · ' + (st.fps || '-') + ' fps · durasi ' + (st.duration || '-') + ' dtk · ' + (st.layers || 0) + ' layer · ' + (st.keyframes || 0) + ' keyframe · ' + (st.effects || 0) + ' efek';
  if (x.bitrate) m += '<br>Bitrate video <b>' + x.bitrate.videoKbps + ' kbps</b> · audio ' + x.bitrate.audioKbps + ' kbps' + (x.bitrate.targetSizeMB ? ' · target <b>' + x.bitrate.targetSizeMB + ' MB</b>' : '');
  if (S.result) m += '<br>Hasil render: <b>' + fmtBytes(S.result.size) + '</b> · ' + (S.result.mime || 'video') + ' · target ' + S.result.presetName;
  if (meta) meta.innerHTML = m;
}

function showResultUI() {
  const r = S.result;
  const wrap = $('#resultContent'), empty = $('#resultEmpty'), vid = $('#resultVideo'), meta = $('#resultMeta');
  if (!wrap || !empty || !vid || !meta) return;
  if (!r) { wrap.classList.add('hidden'); empty.classList.remove('hidden'); return; }
  empty.classList.add('hidden'); wrap.classList.remove('hidden');
  try { if (vid.src !== r.url) { vid.src = r.url; vid.load && vid.load(); } } catch (e) { /* ignore */ }
  const over = r.preset && r.preset.targetSizeMB > 0 && r.size > r.preset.targetSizeMB * 1.05 * 1024 * 1024;
  meta.innerHTML = '<span class="pill ok">' + fmtBytes(r.size) + '</span>' +
    '<span class="pill">' + fmtTime(r.duration) + '</span>' +
    '<span class="pill">' + r.width + '×' + r.height + '</span>' +
    '<span class="pill">' + Math.round((r.videoBps || 0) / 1000) + ' kbps</span>' +
    '<span class="pill">' + E(r.ext ? r.ext.toUpperCase() : 'VIDEO') + '</span>' +
    '<span class="pill">' + E(r.presetName || '') + '</span>' +
    (over ? '<span class="pill warn">melebihi target 5 MB (durasi terlalu panjang)</span>' : '') +
    (r.xmlNote ? '<span class="pill ok">' + E(r.xmlNote) + '</span>' : '');
}

function aiLog(msg, kind = 'info') {
  const box = $('#aiLog'); if (!box) return;
  const d = new Date();
  const ts = [d.getHours(), d.getMinutes(), d.getSeconds()].map(n => String(n).padStart(2, '0')).join(':');
  const line = document.createElement('div');
  line.innerHTML = '<span class="l-time">[' + ts + ']</span> <span class="l-' + E(kind) + '">' + E(msg) + '</span>';
  box.appendChild(line);
  box.scrollTop = box.scrollHeight;
  while (box.children.length > 500) box.removeChild(box.firstChild);
}
function setAiStatus(html) { const el = $('#aiStatus'); if (el) el.innerHTML = html; }

async function copyText(text) {
  try { if (navigator.clipboard && navigator.clipboard.writeText) { await navigator.clipboard.writeText(text); return true; } } catch (e) { /* fallback */ }
  try {
    const ta = document.createElement('textarea'); ta.value = text; ta.setAttribute('readonly', '');
    ta.style.position = 'fixed'; ta.style.left = '-9999px'; ta.style.top = '0';
    document.body.appendChild(ta); ta.focus(); ta.select();
    const ok = document.execCommand('copy'); ta.remove(); return !!ok;
  } catch (e) { return false; }
}

function downloadBlob(blob, name) {
  try {
    const a = document.createElement('a'); const u = URL.createObjectURL(blob);
    a.href = u; a.download = lockName(name); a.style.display = 'none';
    document.body.appendChild(a); a.click();
    setTimeout(() => { try { a.remove(); URL.revokeObjectURL(u); } catch (e) { /* ignore */ } }, 5000);
  } catch (e) { toast('Gagal mengunduh: ' + e.message, 'err'); }
}

/* ---------------- XML preset ---------------- */
const currentXmlPreset = () => { const el = $('#xmlPreset'); return el && el.value ? el.value : '5mb'; };

async function convertXml(presetId = '5mb', opts = {}) {
  const preset = findPreset(presetId);
  let out = null, source = '';
  try {
    const r = await api('/api/alight/xml', { method: 'POST', body: { project: S.project, preset: preset.id } });
    if (r && r.ok && r.xml) { out = r; source = 'server · ' + (r.engine === 'rust' ? 'Rust native' : 'TypeScript'); }
  } catch (e) {
    if (!opts.silent) aiLog('⚠ Server XML gagal: ' + e.message + ' — memakai pembangun XML di browser.', 'warn');
  }
  if (!out) {
    const loc = buildXmlLocal(S.project, preset.id);
    out = Object.assign({ ok: true }, loc);
    source = 'browser (fallback)';
  }
  S.xml = {
    xml: out.xml, filename: out.filename, stats: out.stats, bitrate: out.bitrate,
    preset: out.preset || preset, source,
    engine: out.engine || (source.indexOf('server') === 0 ? 'typescript' : 'browser'), at: Date.now()
  };
  renderXmlUI();
  if (!opts.silent) toast('XML preset siap (' + ((out.preset && out.preset.name) || preset.name) + ' · ' + source + ')', 'ok');
  return S.xml;
}

/* ---------------- proyek: simpan / muat ---------------- */
function projectSnapshot() {
  return {
    app: 'chatnus-alight-motion', version: 1,
    name: S.project.name, width: S.project.width, height: S.project.height, fps: S.project.fps,
    duration: totalDur(), background: S.project.background,
    layers: S.project.layers.map(l => { const c = JSON.parse(JSON.stringify(l)); delete c.mediaId; return c; }),
    effects: JSON.parse(JSON.stringify(S.project.effects || []))
  };
}
function saveProjectJson() {
  try {
    const snap = projectSnapshot();
    const blob = new Blob([JSON.stringify(snap, null, 2)], { type: 'application/json' });
    downloadBlob(blob, lockName(S.project.name) + '.alight.json');
    toast('Proyek disimpan sebagai ' + lockName(S.project.name) + '.alight.json', 'ok');
  } catch (e) { toast('Gagal menyimpan proyek: ' + e.message, 'err'); }
}

function normalizeLayer(l) {
  const type = ['video', 'image', 'audio', 'text', 'shape'].includes(l.type) ? l.type : 'video';
  const base = {
    id: String(l.id || uid(type)), type, name: String(l.name || type), start: clamp(num(l.start, 0), 0, 36000), end: 0,
    x: clamp(num(l.x, 50), -200, 300), y: clamp(num(l.y, 50), -200, 300), scale: clamp(num(l.scale, 100), 1, 2000),
    rotation: num(l.rotation, 0), opacity: clamp(num(l.opacity, 100), 0, 100), hidden: !!l.hidden, blend: String(l.blend || 'source-over'),
    anim: String(l.anim || ''), animDur: clamp(num(l.animDur, 0.7), 0.05, 60),
    flipX: !!l.flipX, flipY: !!l.flipY,
    filter: l.filter && typeof l.filter === 'object' ? Object.assign({}, l.filter) : {},
    keyframes: l.keyframes && typeof l.keyframes === 'object' ? JSON.parse(JSON.stringify(l.keyframes)) : {},
    shadow: l.shadow && typeof l.shadow === 'object' ? {
      x: clamp(num(l.shadow.x, 0), -200, 200), y: clamp(num(l.shadow.y, 10), -200, 200),
      blur: clamp(num(l.shadow.blur, 18), 0, 200), color: isColor(l.shadow.color) ? l.shadow.color : '#000000b3'
    } : null
  };
  base.end = Math.max(base.start + 0.2, clamp(num(l.end, base.start + 4), 0.1, 36000));
  if (type === 'text') Object.assign(base, {
    text: String(l.text || '').slice(0, 500), fontSize: clamp(num(l.fontSize, 96), 8, 600), color: isColor(l.color) ? l.color : '#ffffff',
    fontWeight: String(l.fontWeight || '900').replace(/[^0-9a-zA-Z]/g, '') || '900',
    align: ['left', 'center', 'right'].includes(l.align) ? l.align : 'center',
    fontFamily: String(l.fontFamily || "'Segoe UI', Inter, system-ui, sans-serif").slice(0, 140),
    stroke: isColor(l.stroke) ? l.stroke : '', strokeWidth: clamp(num(l.strokeWidth, 0), 0, 60),
    strokeJoin: ['round', 'bevel', 'miter'].includes(l.strokeJoin) ? l.strokeJoin : 'round',
    textBg: isColor(l.textBg) ? l.textBg : '', w: clamp(num(l.w, 86), 5, 1000), letterSpacing: clamp(num(l.letterSpacing, 0), -30, 80)
  });
  if (type === 'shape') Object.assign(base, {
    shape: SHAPE_NAMES[l.shape] ? l.shape : 'rect',
    fill: isColor(l.fill) ? l.fill : '#ff3b6d', stroke: isColor(l.stroke) ? l.stroke : '', strokeWidth: clamp(num(l.strokeWidth, 0), 0, 60),
    strokeCap: ['round', 'butt', 'square'].includes(l.strokeCap) ? l.strokeCap : 'round',
    strokeJoin: ['round', 'bevel', 'miter'].includes(l.strokeJoin) ? l.strokeJoin : 'round',
    w: clamp(num(l.w, 36), 1, 1000), h: clamp(num(l.h, 14), 1, 1000), radius: clamp(num(l.radius, 12), 0, 500)
  });
  if (type === 'video' || type === 'image' || type === 'audio') Object.assign(base, {
    fileName: String(l.fileName || l.name || ''), mediaId: l.mediaId || '', fit: l.fit === 'contain' ? 'contain' : 'cover',
    w: clamp(num(l.w, 100), 1, 1000), h: clamp(num(l.h, 100), 1, 1000), speed: clamp(num(l.speed, 1), 0.1, 16),
    volume: clamp(num(l.volume, 100), 0, 100), trimStart: clamp(num(l.trimStart, 0), 0, 36000)
  });
  return base;
}

async function loadProjectJson(file) {
  try {
    const text = await file.text();
    const data = JSON.parse(text);
    const p = data && data.project ? data.project : data;
    if (!p || !Array.isArray(p.layers)) throw new Error('file proyek tidak valid (tidak ada daftar layer)');
    pause();
    for (const l of S.project.layers) releaseLayerRuntime(l);
    for (const k of Object.keys(S.runtime)) delete S.runtime[k];
    S.project.name = String(p.name || 'Proyek Alight Motion').slice(0, 80);
    S.project.width = clamp(Math.round(num(p.width, 1080)), 16, 7680);
    S.project.height = clamp(Math.round(num(p.height, 1920)), 16, 7680);
    S.project.fps = clamp(Math.round(num(p.fps, 30)), 1, 120);
    S.project.duration = clamp(num(p.duration, 10), 1, 600);
    S.project.background = isColor(p.background) ? p.background : '#000000';
    S.project.layers = p.layers.filter(l => l && typeof l === 'object').map(normalizeLayer);
    S.project.effects = Array.isArray(p.effects) ? p.effects.filter(x => x && typeof x === 'object').map(x => ({
      id: x.id || uid('ef'), type: String(x.type || 'vignette'), start: clamp(num(x.start, 0), 0, 36000),
      end: Math.max(0.2, clamp(num(x.end, S.project.duration), 0, 36000)), intensity: clamp(num(x.intensity, 0.5), 0, 1)
    })) : [];
    for (const l of S.project.layers) relinkMedia(l);
    S.sel = null; S.time = 0; S.tool = null; S.xml = null; S.result = null; S.recentId = null;
    hidePanelHead(); const dp = $('#dockPanel'); if (dp) { dp.classList.add('hidden'); dp.innerHTML = ''; }
    S.history = []; S.histIdx = -1; commit('Muat proyek');
    setView('editor');
    refreshAll(); resizeStage();
    toast('Proyek dimuat: ' + S.project.layers.length + ' layer, ' + S.project.effects.length + ' efek. Layer media perlu file yang sama bila belum ada di bin.', 'ok');
    return true;
  } catch (e) {
    toast('Gagal memuat proyek JSON: ' + (e && e.message ? e.message : e), 'err');
    return false;
  }
}

/* ---------------- audio ---------------- */
function ensureAudioDest() {
  const AC = window.AudioContext || window.webkitAudioContext;
  if (!AC) return null;
  if (!S.audioCtx) { S.audioCtx = new AC(); S.audioDest = S.audioCtx.createMediaStreamDestination(); }
  try { if (S.audioCtx.state === 'suspended') { const p = S.audioCtx.resume(); if (p && p.catch) p.catch(() => {}); } } catch (e) { /* ignore */ }
  return S.audioDest;
}
function restoreAudioPreview(audioDest) {
  if (!audioDest || !S.audioCtx) return;
  for (const id of Object.keys(S.runtime)) {
    const rt = S.runtime[id];
    if (rt && rt.audioSrc) {
      try { rt.audioSrc.disconnect(); } catch (e) { /* ignore */ }
      try { rt.audioSrc.connect(S.audioCtx.destination); } catch (e) { /* ignore */ }
    }
  }
}

/* ---------------- render video (MediaRecorder + captureStream) ---------------- */
async function doRender() {
  if (S.rendering) { toast('Render sedang berjalan…'); return; }
  if (S.aiBusy) { toast('Tunggu proses AI selesai dulu', 'err'); return; }
  const preset = findPreset($('#presetSel') ? $('#presetSel').value : '5mb');
  if (preset.container === 'xml' || preset.id === 'xml') {
    if ($('#xmlPreset')) $('#xmlPreset').value = '5mb';
    await convertXml('5mb'); switchTab('out'); return;
  }
  if (!(S.project.layers || []).some(l => l && !l.hidden)) { toast('Tambahkan media, teks, atau bentuk dulu sebelum render', 'err'); return; }
  if (typeof MediaRecorder === 'undefined' || !HTMLCanvasElement.prototype.captureStream) {
    toast('Browser ini tidak mendukung MediaRecorder/captureStream. Gunakan Chrome/Edge/Firefox terbaru.', 'err'); return;
  }
  pause();
  S.rendering = true;
  const btn = $('#btnRender');
  if (btn) { btn.disabled = true; btn.innerHTML = '<span class="spin"></span> Merender…'; }
  const progWrap = $('#renderProgWrap'), prog = $('#renderProg'), stEl = $('#renderStatus');
  if (progWrap) progWrap.classList.remove('hidden');
  if (prog) prog.style.width = '0%';
  const setSt = t => { if (stEl) stEl.textContent = t; };
  const setProg = p => { if (prog) prog.style.width = Math.round(clamp(p, 0, 1) * 100) + '%'; };
  setSt('Menyiapkan perekaman…');
  switchTab('out');
  let rc = null, stream = null, rec = null, rafId = 0, recDone = null, audioDest = null;
  try {
    const duration = totalDur();
    const ps = clamp(num(preset.scale, 1), 0.1, 2);
    let W0 = Math.round(num(S.project.width, 1080) * ps), H0 = Math.round(num(S.project.height, 1920) * ps);
    if (preset.aspect === '9:16') { W0 = 1080; H0 = 1920; }
    else if (preset.aspect === '1:1') { W0 = 1080; H0 = 1080; }
    const cap = 1920, k = Math.min(1, cap / Math.max(W0, H0));
    const W = Math.max(16, Math.round(W0 * k / 2) * 2), H = Math.max(16, Math.round(H0 * k / 2) * 2);

    let br;
    if (preset.targetSizeMB > 0) br = computeBitrate(duration, preset.targetSizeMB, 96, 0.88);
    else {
      const vk = preset.id === '720p' ? 5000 : (preset.aspect ? 8000 : 9000), ak = 128;
      br = { targetSizeMB: 0, targetBytes: 0, durationSec: duration, totalKbps: vk + ak, videoKbps: vk, videoBps: vk * 1000, audioKbps: ak, overhead: 1 };
    }
    const fps = clamp(preset.fps || S.project.fps || 30, 1, 60);

    const candidates = [
      'video/mp4;codecs=avc1.640028,mp4a.40.2', 'video/mp4;codecs=avc1.42E01E,mp4a.40.2', 'video/mp4;codecs=avc1,mp4a.40.2',
      'video/mp4', 'video/webm;codecs=vp9,opus', 'video/webm;codecs=vp8,opus', 'video/webm'
    ];
    let mime = '';
    for (const m of candidates) { try { if (MediaRecorder.isTypeSupported(m)) { mime = m; break; } } catch (e) { /* ignore */ } }

    rc = document.createElement('canvas'); rc.width = W; rc.height = H;
    const rctx = rc.getContext('2d');
    ensureRendererRef();
    const renderer = S.renderer;

    try {
      const withAudio = S.project.layers.some(l => l && (l.type === 'video' || l.type === 'audio') && num(l.volume, 100) > 0 && S.runtime[l.id] && S.runtime[l.id].el);
      if (withAudio) audioDest = ensureAudioDest();
      if (audioDest) {
        const ctxA = S.audioCtx;
        for (const l of S.project.layers) {
          const rt = S.runtime[l.id];
          if (!rt || !rt.el || (l.type !== 'video' && l.type !== 'audio')) continue;
          if (!rt.audioSrc) { try { rt.audioSrc = ctxA.createMediaElementSource(rt.el); } catch (e) { rt.audioSrc = null; } }
          if (rt.audioSrc) {
            try { rt.audioSrc.disconnect(); } catch (e) { /* ignore */ }
            try { rt.audioSrc.connect(audioDest); } catch (e) { /* ignore */ }
          }
        }
      }
    } catch (e) { audioDest = null; }

    setSt('Menyiapkan encoder ' + W + '×' + H + ' · ' + fps + ' fps · ' + Math.round(br.videoBps / 1000) + ' kbps');
    S.time = 0;
    try { renderer.draw(rctx, W, H, 0, { playing: false }); } catch (e) { /* ignore */ }
    await sleep(80);

    stream = rc.captureStream(fps);
    if (audioDest) { try { for (const tr of audioDest.stream.getAudioTracks()) stream.addTrack(tr); } catch (e) { /* ignore */ } }
    const mrOpts = {};
    if (mime) mrOpts.mimeType = mime;
    mrOpts.videoBitsPerSecond = Math.round(br.videoBps);
    if (audioDest && br.audioKbps > 0) mrOpts.audioBitsPerSecond = Math.round(br.audioKbps * 1000);
    rec = new MediaRecorder(stream, mrOpts);
    const chunks = [];
    rec.ondataavailable = ev => { if (ev.data && ev.data.size) chunks.push(ev.data); };
    recDone = new Promise(resolve => { rec.onstop = () => resolve(); });
    rec.start(250);
    await sleep(120);

    const t0 = performance.now();
    let lastUi = -1;
    await new Promise(resolve => {
      const step = () => {
        const t = (performance.now() - t0) / 1000;
        if (t >= duration) { try { renderer.draw(rctx, W, H, duration, { playing: false }); } catch (e) { /* ignore */ } resolve(); return; }
        try { renderer.draw(rctx, W, H, t, { playing: true }); } catch (e) { /* lanjutkan frame berikutnya */ }
        if (t - lastUi > 0.12) {
          lastUi = t; setProg(t / duration);
          setSt('Merekam ' + fmtTime(t) + ' / ' + fmtTime(duration) + ' (real-time) · ' + Math.round(br.videoBps / 1000) + ' kbps · ' + W + '×' + H);
          S.time = t; updateTimeUI();
        }
        rafId = requestAnimationFrame(step);
      };
      rafId = requestAnimationFrame(step);
    });
    setProg(0.99);
    try { if (rec.state !== 'inactive') rec.stop(); } catch (e) { /* ignore */ }
    await Promise.race([recDone, sleep(2500)]);
    try { stream.getVideoTracks().forEach(tr => tr.stop()); } catch (e) { /* ignore */ }

    const type = String(rec.mimeType || mime || 'video/webm').split(';')[0] || 'video/webm';
    const blob = new Blob(chunks, { type });
    if (!blob.size) throw new Error('hasil rekaman kosong — coba durasi lebih pendek atau browser lain');
    const realExt = type.indexOf('mp4') >= 0 ? 'mp4' : 'webm';
    if (S.result && S.result.url) { try { URL.revokeObjectURL(S.result.url); } catch (e) { /* ignore */ } }
    const stamp = new Date().toISOString().replace(/[-:]/g, '').slice(0, 13);
    const outName = lockName(S.project.name) + (preset.id === '5mb' ? '-preset-5mb' : '-' + preset.id) + '-' + stamp + '.' + realExt;
    S.result = {
      url: URL.createObjectURL(blob), blob, name: outName, size: blob.size, duration: round2(duration), width: W, height: H,
      videoBps: br.videoBps, audioKbps: br.audioKbps, bitrateKbps: br.videoKbps, mime: rec.mimeType || type, ext: realExt,
      preset, presetName: preset.name, targetBytes: br.targetBytes || 0
    };
    setProg(1);
    setSt('Render selesai: ' + fmtBytes(blob.size) + ' (' + realExt.toUpperCase() + ').');
    showResultUI();

    let note = '';
    try {
      const xml = await convertXml('5mb', { silent: true });
      if (xml) { const copied = await copyText(xml.xml); note = copied ? 'XML 5MB siap & disalin' : 'XML 5MB siap'; }
    } catch (e) { note = 'XML 5MB gagal dibuat'; }
    S.result.xmlNote = note;
    showResultUI(); renderXmlUI();
    toast('Render selesai: ' + fmtBytes(blob.size) + ' · ' + note, 'ok');
    aiLog('🎬 Render selesai: ' + outName + ' (' + fmtBytes(blob.size) + ', ' + W + '×' + H + ', ' + realExt.toUpperCase() + '). ' + note + '.', 'ok');
  } catch (err) {
    const msg = err && err.message ? err.message : String(err);
    setSt('Render gagal: ' + msg);
    toast('Render gagal: ' + msg, 'err');
    aiLog('✖ Render gagal: ' + msg, 'err');
  } finally {
    cancelAnimationFrame(rafId);
    try { if (stream) stream.getVideoTracks().forEach(tr => tr.stop()); } catch (e) { /* ignore */ }
    try { if (rec && rec.state !== 'inactive') rec.stop(); } catch (e) { /* ignore */ }
    restoreAudioPreview(audioDest);
    S.rendering = false;
    S.time = 0; updateTimeUI(); draw();
    if (btn) { btn.disabled = false; btn.innerHTML = '▶ Render'; }
    if (progWrap) setTimeout(() => { if (!S.rendering) progWrap.classList.add('hidden'); }, 1200);
  }
}

/* ---------------- AI edit ---------------- */
async function runAi() {
  if (S.aiBusy) return;
  const promptEl = $('#aiPrompt');
  const prompt = String((promptEl && promptEl.value) || '').trim();
  if (!prompt) { toast('Tulis instruksi dulu, misalnya "buat sinematik dan tambahkan judul"', 'err'); if (promptEl) promptEl.focus(); return; }
  if (S.rendering) { toast('Tunggu proses render selesai', 'err'); return; }
  S.aiBusy = true;
  const btn = $('#btnAiRun');
  if (btn) { btn.disabled = true; btn.innerHTML = '<span class="spin"></span> AI sedang mengedit…'; }
  const box = $('#aiLog'); if (box) box.innerHTML = '';
  const reply = $('#aiReply'); if (reply) reply.textContent = '';
  setAiStatus('<span class="spin"></span> AI bekerja…');
  switchTab('ai');
  const t0 = performance.now();
  try {
    aiLog('── Permintaan baru: "' + prompt + '"', 'op');
    aiLog('📋 Membaca proyek: ' + S.project.layers.length + ' layer, ' + (S.project.effects || []).length + ' efek, durasi ' + round2(totalDur()) + ' dtk, kanvas ' + S.project.width + '×' + S.project.height, 'info');
    let plan = null, viaAi = false;
    aiLog('🌐 Mengirim ringkasan proyek + instruksi ke AI ChatNUS (/api/alight/ai)…', 'info');
    try {
      const ctrl = new AbortController();
      const tm = setTimeout(() => { try { ctrl.abort(); } catch (e) { /* ignore */ } }, 90000);
      let r;
      try {
        r = await api('/api/alight/ai', {
          method: 'POST', signal: ctrl.signal,
          body: {
            maxTokens: 1800,
            messages: [
              { role: 'system', content: AI_SYSTEM_PROMPT },
              { role: 'user', content: 'Ringkasan proyek saat ini (JSON):\n' + JSON.stringify(projectSummary(S.project)) + '\n\nInstruksi pengguna: ' + prompt }
            ]
          }
        });
      } finally { clearTimeout(tm); }
      if (!r || !r.ok || !r.text) throw new Error((r && r.error) || 'jawaban AI kosong');
      aiLog('✅ AI merespons' + ((r.provider || r.model) ? ' via ' + [r.provider, r.model].filter(Boolean).join(' / ') : '') + ' (' + (Math.round((performance.now() - t0) / 100) / 10) + ' dtk)', 'ok');
      aiLog('🧩 Mengurai rencana edit (JSON)…', 'info');
      plan = parseAiPlan(r.text); viaAi = true;
      if (plan.reply) aiLog('💬 ' + plan.reply, 'ok');
      aiLog('📝 Rencana AI: ' + plan.ops.length + ' operasi', 'info');
    } catch (err) {
      const em = err && err.name === 'AbortError' ? 'timeout 90 dtk' : (err && err.message ? err.message : String(err));
      aiLog('⚠ AI tidak tersedia: ' + em, 'warn');
      aiLog('🧠 Beralih ke perencana lokal (mode offline): menganalisis kata kunci instruksi…', 'info');
      plan = heuristicPlan(S.project, prompt);
      await sleep(140);
      if (plan.reply) aiLog('💬 ' + plan.reply, 'ok');
      aiLog('📝 Rencana lokal: ' + plan.ops.length + ' operasi', 'info');
    }
    if (!plan || !Array.isArray(plan.ops) || !plan.ops.length) throw new Error('tidak ada operasi edit yang bisa diterapkan');
    aiLog('⚙ Menerapkan ' + plan.ops.length + ' operasi ke proyek…', 'op');
    const res = await applyOps(S.project, plan.ops, aiLog, { pauseMs: 150 });
    aiLog('🏁 Selesai dalam ' + (Math.round((performance.now() - t0) / 100) / 10) + ' dtk — ' + res.ok + ' berhasil, ' + res.fail + ' dilewati.', res.fail ? 'warn' : 'ok');
    if (reply) reply.textContent = (plan.reply ? '💬 ' + plan.reply + '\n' : '') + '✅ ' + res.ok + ' perubahan diterapkan' + (res.fail ? ' (' + res.fail + ' dilewati)' : '') + ' · mode ' + (viaAi ? 'AI' : 'lokal');
    setAiStatus(viaAi ? '✓ selesai (AI)' : '✓ selesai (lokal)');
    S.sel = null;
    if (S.view !== 'editor') setView('editor');
    refreshAll();
    try {
      await convertXml(currentXmlPreset(), { silent: true });
      aiLog('◇ XML preset diperbarui mengikuti perubahan (' + (S.xml && S.xml.preset ? S.xml.preset.id.toUpperCase() : 'XML') + ').', 'info');
    } catch (e) { /* ignore */ }
    if (res.ok) toast('AI edit selesai: ' + res.ok + ' perubahan diterapkan', 'ok');
    else toast('Tidak ada perubahan diterapkan — coba instruksi lain', 'err');
  } catch (err) {
    const msg = err && err.message ? err.message : String(err);
    aiLog('✖ Gagal: ' + msg, 'err');
    setAiStatus('✖ gagal');
    if (reply) reply.textContent = 'Gagal menjalankan edit AI: ' + msg;
  } finally {
    S.aiBusy = false;
    if (btn) { btn.disabled = false; btn.innerHTML = '✦ Edit dengan AI'; }
  }
}

/* ---------------- refresh & inisialisasi ---------------- */
function refreshAll() {
  const p = S.project;
  if (S.sel && !findLayer(S.sel)) { S.sel = null; S.tool = null; }
  if (S.tool && (!S.sel || !selLayer() || !toolListFor(selLayer()).includes(S.tool))) S.tool = null;
  const pn = $('#projName'); if (pn && document.activeElement !== pn) pn.value = p.name || '';
  const cs = $('#canvasSize'); if (cs) cs.textContent = p.width + '×' + p.height;
  renderMedia(); renderLayers(); renderTimeline(); renderDock(); renderFx(); renderXmlUI(); showResultUI(); syncSettingsUI();
  if (S.sheet === 'sheetAdd' && S.addTab === 'audio') renderAddPane('audio');
  if (S.tool && S.sel && selLayer()) { showPanelHead(); renderDockPanel(); const dp = $('#dockPanel'); if (dp) dp.classList.remove('hidden'); }
  else { hidePanelHead(); const dp = $('#dockPanel'); if (dp) { dp.classList.add('hidden'); dp.innerHTML = ''; } }
  refreshStageEmpty(); updateTimeUI(); draw();
  const psel = $('#presetSel');
  if (psel) {
    if (!psel.value) psel.value = '5mb';
    const pr = findPreset(psel.value);
    const op = $('#outPreset'); if (op) op.textContent = pr.name;
    const pd = $('#presetDesc'); if (pd) pd.textContent = pr.description || '';
    const lp = $('#btnLoop'); if (lp) lp.classList.toggle('on', !!S.loop);
    const pb = $('#btnPlay'); if (pb) pb.innerHTML = S.playing ? ICONS.pause : ICONS.play;
  }
  updateHistoryButtons();
  schedulePersistRecent();
}

function openNewProjectSheet() {
  S.npAspect = '9:16'; S.npTab = 'proyek'; S.npElement = 'kosong';
  const fresh = !S.recentId && !S.project.layers.length && S.project.name === 'Proyek Alight Motion';
  const npName = $('#npName'); if (npName) npName.value = fresh ? 'Proyek Baru 1' : bumpProjectName(S.project.name);
  const bg = $('#npBg'); if (bg) bg.value = '#000000';
  const res = $('#npRes'); if (res) res.value = '1080';
  const fps = $('#npFps'); if (fps) fps.value = '30';
  const w = $('#npW'); if (w) w.value = '1080';
  const h = $('#npH'); if (h) h.value = '1920';
  renderAddPane(S.addTab);
  refreshNpUI();
  openSheet('sheetNewProject');
}

function attachEvents() {
  const on = (sel, ev, fn, opts) => { const el = $(sel); if (el) el.addEventListener(ev, fn, opts); };
  const onDoc = (fn) => document.addEventListener('click', fn, true);

  /* ---------- topbar & transport ---------- */
  on('#projName', 'input', e => { S.project.name = String(e.target.value || '').slice(0, 80) || 'Proyek Alight Motion'; });
  on('#projName', 'change', e => { commit('Nama proyek'); schedulePersistRecent(); if (document.activeElement === e.target) e.target.blur(); });
  on('#btnHome', 'click', () => { pause(); closeSheet(); closeTool(); setView('home'); renderHome(); });
  on('#btnSettings', 'click', () => openSheet('sheetSettings'));
  on('#btnExportOpen', 'click', () => openSheet('sheetExport'));
  on('#btnHomeMenu', 'click', e => { e.stopPropagation(); const mm = $('#homeMenu'); if (mm) mm.classList.toggle('hidden'); });
  on('#btnHomeAvatar', 'click', () => openSheet('sheetAi'));
  on('#btnNewProjectHome', 'click', openNewProjectSheet);
  on('#btnNavPlus', 'click', openNewProjectSheet);
  on('#btnHomeSeeAll', 'click', () => { const rl = $('#recentList'); if (rl && rl.scrollIntoView) rl.scrollIntoView({ behavior: 'smooth', block: 'start' }); });
  on('#btnPanelBack', 'click', closeTool);
  on('#btnPanelDup', 'click', () => { if (S.sel) duplicateLayer(S.sel); });
  on('#btnPanelDel', 'click', () => { if (S.sel) deleteLayer(S.sel); });
  on('#btnStageZoom', 'click', () => { resizeStage(); toast('Kanvas dipaskan ke layar'); });
  on('#btnFit', 'click', () => { resizeStage(); toast('Kanvas dipaskan ke layar'); });
  on('#btnDup', 'click', () => { if (S.sel) duplicateLayer(S.sel); else toast('Pilih layer dulu untuk diduplikat', 'err'); });
  on('#btnUndo', 'click', () => applyHistory(-1));
  on('#btnRedo', 'click', () => applyHistory(1));
  on('#btnPlay', 'click', () => togglePlay());
  on('#btnPrev', 'click', () => seek(S.time - 1));
  on('#btnNext', 'click', () => seek(S.time + 1));
  on('#btnLoop', 'click', () => { S.loop = !S.loop; const b = $('#btnLoop'); if (b) b.classList.toggle('on', S.loop); toast(S.loop ? 'Putar berulang aktif' : 'Putar berulang nonaktif'); });

  /* ---------- media impor ---------- */
  on('#btnImport', 'click', () => { const fi = $('#fileInput'); if (fi) fi.click(); });
  on('#fileInput', 'change', e => { const files = Array.from(e.target.files || []); e.target.value = ''; if (files.length) importFiles(files); });
  on('#sheetAdd', 'click', e => { if (e.target.closest && e.target.closest('[data-add-audio-import]')) { const fi = $('#fileInput'); if (fi) fi.click(); } });
  on('#sheetAdd', 'click', onMediaClick);

  /* ---------- timeline & side layer ---------- */
  const tl = $('#timeline');
  if (tl) {
    tl.addEventListener('pointerdown', timelinePointerDown);
    tl.addEventListener('dblclick', e => { const bar = e.target.closest && e.target.closest('.tl-bar'); if (!bar) return; const id = bar.getAttribute('data-lid'); const l = findLayer(id); if (l) { selectLayer(id); openTool(toolListFor(l)[0] || 'transform'); } });
  }
  on('#tlSideL', 'click', e => {
    const eye = e.target.closest && e.target.closest('.tl-eye');
    const head = e.target.closest && e.target.closest('.tl-head');
    if (eye && head) { const l = findLayer(head.getAttribute('data-lid')); if (l) { l.hidden = !l.hidden; commit(l.hidden ? 'Sembunyikan layer' : 'Tampilkan layer'); refreshAll(); } return; }
    if (head) { const l = findLayer(head.getAttribute('data-lid')); if (l) { selectLayer(l.id); if (!S.tool) openTool(toolListFor(l)[0] || 'transform'); } }
  });
  window.addEventListener('pointermove', e => { timelinePointerMove(e); stagePointerMove(e); });
  window.addEventListener('pointerup', () => { timelinePointerUp(); stagePointerUp(); });
  window.addEventListener('pointercancel', () => { timelinePointerUp(); stagePointerUp(); });

  /* ---------- kanvas ---------- */
  const cv = $('#stage');
  if (cv) {
    cv.addEventListener('pointerdown', e => { stagePointerDown(e); if (S.drag) { const l = selLayer(); if (l && !S.tool) openTool(toolListFor(l)[0] || 'transform'); } });
    cv.addEventListener('pointermove', stagePointerMove);
    cv.addEventListener('pointerup', stagePointerUp);
    cv.addEventListener('pointercancel', stagePointerUp);
  }

  /* ---------- daftar layer ---------- */
  on('#layerList', 'click', onLayerClick);

  /* ---------- panel dock (tool) ---------- */
  const dp = $('#dockPanel');
  if (dp) { dp.addEventListener('input', onPanelEvent); dp.addEventListener('change', onPanelEvent); dp.addEventListener('click', onPanelEvent); }

  /* ---------- browser efek ---------- */
  const tf = $('#tab-fx');
  if (tf) { tf.addEventListener('input', onFxEvent); tf.addEventListener('change', onFxEvent); tf.addEventListener('click', onFxEvent); }
  on('#fxSearch', 'input', e => { S.fxQuery = String(e.target.value || ''); renderFx(); });

  /* ---------- pengaturan proyek ---------- */
  const sb = $('#settingsBody');
  if (sb) { sb.addEventListener('input', onSettingsEvent); sb.addEventListener('change', onSettingsEvent); }

  /* ---------- proyek baru ---------- */
  on('#btnCreateProject', 'click', createNewProject);
  on('#btnCreateProject2', 'click', createNewProject);
  on('#btnNpClose', 'click', () => closeSheet('sheetNewProject'));
  on('#npClearName', 'click', () => { const n = $('#npName'); if (n) { n.value = ''; n.focus(); } });
  ['#npRes', '#npFps', '#npBg'].forEach(sel => on(sel, 'change', () => { syncNpBg(); refreshNpUI(); }));
  ['#npW', '#npH'].forEach(sel => on(sel, 'input', () => refreshNpUI()));
  on('#npBg', 'input', syncNpBg);

  /* ---------- preset, ekspor, XML ---------- */
  on('#presetSel', 'change', e => {
    const pr = findPreset(e.target.value);
    const op = $('#outPreset'); if (op) op.textContent = pr.name;
    const pd = $('#presetDesc'); if (pd) pd.textContent = pr.description || '';
    toast('Preset ekspor: ' + pr.name + ' — ' + pr.description);
  });
  on('#btnRender', 'click', () => { doRender(); });
  on('#btnSave', 'click', saveProjectJson);
  on('#btnClose', 'click', () => {
    try {
      if (window.parent && window.parent !== window) { window.parent.postMessage({ type: 'nus-alight-close' }, '*'); return; }
      if (history.length > 1) history.back(); else toast('Tutup tab untuk keluar dari editor.');
    } catch (e) { toast('Tutup tab untuk keluar dari editor.'); }
  });
  on('#btnDownload', 'click', () => {
    if (S.result && S.result.blob) { downloadBlob(S.result.blob, S.result.name); toast('Mengunduh ' + S.result.name + ' (' + fmtBytes(S.result.size) + ')', 'ok'); }
    else toast('Belum ada hasil render', 'err');
  });
  on('#btnResultXml', 'click', async () => {
    const xs = $('#xmlPreset'); if (xs) xs.value = '5mb';
    await convertXml('5mb');
    const copied = S.xml ? await copyText(S.xml.xml) : false;
    toast(copied ? 'XML preset 5MB dibuat & disalin ke clipboard' : 'XML preset 5MB dibuat — klik Salin XML / Unduh XML', 'ok');
  });
  on('#btnMakeXml', 'click', async () => { await convertXml(currentXmlPreset()); });
  on('#btnXml5mb', 'click', async () => { const xs = $('#xmlPreset'); if (xs) xs.value = '5mb'; await convertXml('5mb'); });
  on('#xmlPreset', 'change', async e => { if (S.xml) await convertXml(e.target.value, { silent: true }); });
  on('#btnCopyXml', 'click', async () => {
    try {
      const x = S.xml || await convertXml(currentXmlPreset(), { silent: true });
      if (!x) return;
      const ok = await copyText(x.xml);
      toast(ok ? 'XML disalin ke clipboard (' + x.filename + ')' : 'Clipboard diblokir browser — gunakan tombol Unduh XML', ok ? 'ok' : 'err');
    } catch (e) { toast('Gagal menyalin XML: ' + e.message, 'err'); }
  });
  on('#btnDownloadXml', 'click', async () => {
    try {
      const x = S.xml || await convertXml(currentXmlPreset(), { silent: true });
      if (!x) return;
      downloadBlob(new Blob([x.xml], { type: 'application/xml' }), x.filename);
      toast('Mengunduh ' + x.filename, 'ok');
    } catch (e) { toast('Gagal mengunduh XML: ' + e.message, 'err'); }
  });

  /* ---------- AI ---------- */
  on('#aiChips', 'click', e => {
    const c = e.target.closest && e.target.closest('.chip'); if (!c) return;
    const ta = $('#aiPrompt'); if (ta) { ta.value = c.getAttribute('data-p') || ''; ta.focus(); }
  });
  on('#btnAiRun', 'click', () => { runAi(); });
  on('#btnAiClear', 'click', () => { const b = $('#aiLog'); if (b) b.innerHTML = ''; const r = $('#aiReply'); if (r) r.textContent = ''; setAiStatus(''); });
  on('#aiPrompt', 'keydown', e => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); runAi(); } });

  /* ---------- delegasi klik global (data-*) ---------- */
  document.addEventListener('click', e => {
    const t = e.target; if (!t || !t.closest) return;
    /* tutup menu beranda bila klik di luar */
    const mm = $('#homeMenu');
    if (mm && !mm.classList.contains('hidden') && !t.closest('#homeMenu') && !t.closest('#btnHomeMenu')) mm.classList.add('hidden');

    const sheetClose = t.closest('[data-sheet-close]');
    if (sheetClose) { const sh = sheetClose.closest('.sheet'); closeSheet(sh ? sh.id : undefined); return; }
    const tabEl = t.closest('[data-tab]');
    if (tabEl) { e.preventDefault(); switchTab(tabEl.getAttribute('data-tab')); return; }
    const toolEl = t.closest('[data-tool]');
    if (toolEl) {
      const name = toolEl.getAttribute('data-tool');
      const l = selLayer();
      if (toolEl.hasAttribute('data-locked') || !l) {
        toast('Pilih layer dulu (ketuk layer di kanvas / timeline) untuk memakai tool ' + ((TOOLS[name] && TOOLS[name].name) || name), 'err');
        if (S.tool === name) { closeTool(); renderDock(); }
        return;
      }
      if (S.tool === name && !toolEl.classList.contains('locked')) { closeTool(); return; }
      openTool(name);
      return;
    }
    const openS = t.closest('[data-open-sheet]');
    if (openS) {
      const id = openS.getAttribute('data-open-sheet');
      if (id === 'sheetNewProject') openNewProjectSheet(); else openSheet(id);
      return;
    }
    const addTabOpen = t.closest('[data-addtab-open]');
    if (addTabOpen) { renderAddPane(addTabOpen.getAttribute('data-addtab-open')); openSheet('sheetAdd'); return; }
    const sheetBtn = t.closest('[data-sheet]');
    if (sheetBtn) {
      const id = sheetBtn.getAttribute('data-sheet');
      if (id === 'sheetNewProject') openNewProjectSheet(); else openSheet(id);
      return;
    }
    const addTab = t.closest('[data-addtab]');
    if (addTab) { S.addTab = addTab.getAttribute('data-addtab'); renderAddPane(S.addTab); return; }
    const addShape = t.closest('[data-add-shape]');
    if (addShape) {
      const kind = addShape.getAttribute('data-add-shape');
      if (!S.view) S.view = 'editor';
      addShapeLayer(kind);
      closeSheet('sheetAdd');
      if ($('#editorView') && $('#editorView').classList.contains('hidden')) setView('editor');
      openTool('shape');
      toast('Bentuk ' + ((SHAPE_NAMES[kind]) || kind) + ' ditambahkan di ' + S.time.toFixed(1) + ' dtk', 'ok');
      return;
    }
    const addObj = t.closest('[data-add-obj]');
    if (addObj) { addObjPreset(addObj.getAttribute('data-add-obj')); return; }
    const addFree = t.closest('[data-add-free]');
    if (addFree) {
      const k = addFree.getAttribute('data-add-free');
      if (k === 'text') { S.histLock = true; const l = addTextLayer({}); S.histLock = false; commit('Tambah teks'); refreshAll(); closeSheet('sheetAdd'); if ($('#editorView').classList.contains('hidden')) setView('editor'); openTool('text'); toast('Teks baru ditambahkan', 'ok'); }
      else {
        const kind = k === 'vector' || k === 'rect' ? 'rect' : 'line';
        addShapeLayer(kind, k === 'vector' ? { name: 'Vektor Baru', w: 44, h: 26, radius: 12 } : {});
        closeSheet('sheetAdd'); if ($('#editorView').classList.contains('hidden')) setView('editor'); openTool(k === 'line' ? 'border' : 'shape');
        toast((k === 'line' ? 'Garis' : k === 'vector' ? 'Vektor' : 'Kotak') + ' ditambahkan', 'ok');
      }
      return;
    }
    const addTpl = t.closest('[data-add-tpl]');
    if (addTpl) {
      const tpl = findTemplate(addTpl.getAttribute('data-add-tpl'));
      if (tpl) {
        S.histLock = true; O.last = null; const n = addTemplateLayers(tpl); S.histLock = false;
        commit('Tambah templat ' + tpl.name); refreshAll(); closeSheet('sheetAdd'); if ($('#editorView').classList.contains('hidden')) setView('editor');
        if (O.last) openTool(O.last.type === 'text' ? 'text' : (O.last.type === 'shape' ? 'shape' : 'transform'));
        toast(n + ' layer templat "' + tpl.name + '" ditambahkan ke timeline', 'ok');
      }
      return;
    }
    const homeAct = t.closest('[data-home-act]');
    if (homeAct) {
      const a = homeAct.getAttribute('data-home-act'); if (mm) mm.classList.add('hidden');
      if (a === 'new') openNewProjectSheet();
      else if (a === 'import') { const fi = $('#fileInput'); if (fi) fi.click(); }
      else if (a === 'ai') openSheet('sheetAi');
      else if (a === 'about') openSheet('sheetTutorial');
      else if (a === 'tutorial') openSheet('sheetTutorial');
      return;
    }
    const nav = t.closest('[data-nav]');
    if (nav) {
      const v = nav.getAttribute('data-nav');
      $$('.home-nav [data-nav]').forEach(b => b.classList.toggle('on', b === nav));
      if (v === 'tutorial') openSheet('sheetTutorial');
      else if (v === 'template') { const tr = $('#templateRow'); if (tr && tr.scrollIntoView) tr.scrollIntoView({ behavior: 'smooth', block: 'center' }); }
      else if (v === 'projects') { const rl = $('#recentList'); if (rl && rl.scrollIntoView) rl.scrollIntoView({ behavior: 'smooth', block: 'center' }); }
      else { const hs = $('#homeScroll'); if (hs) hs.scrollTop = 0; }
      return;
    }
    const homeTab = t.closest('[data-home-tab]');
    if (homeTab) { const tr = $('#templateRow'); if (tr && tr.scrollIntoView) tr.scrollIntoView({ behavior: 'smooth', block: 'center' }); return; }
    const tplCard = t.closest('[data-tpl]');
    if (tplCard) {
      const tpl = findTemplate(tplCard.getAttribute('data-tpl'));
      if (tpl) applyTemplate(tpl);
      return;
    }
    const recDel = t.closest('[data-recent-del]');
    if (recDel) { e.stopPropagation(); removeRecent(recDel.getAttribute('data-recent-del')); toast('Proyek dihapus dari daftar terbaru'); return; }
    const rec = t.closest('[data-recent]');
    if (rec) { openRecent(rec.getAttribute('data-recent')); return; }
    const npAspect = t.closest('[data-np-aspect]');
    if (npAspect) { S.npAspect = npAspect.getAttribute('data-np-aspect'); S.npTab = 'proyek'; refreshNpUI(); return; }
    const npTab = t.closest('[data-nptab]');
    if (npTab) { S.npTab = npTab.getAttribute('data-nptab'); refreshNpUI(); return; }
    const npEl = t.closest('[data-np-el]');
    if (npEl) { S.npElement = npEl.getAttribute('data-np-el'); refreshNpUI(); return; }
    if (t.closest('#sheetNewProject')) {
      if (!t.closest('.np-chip') && !t.closest('.np-el-card')) {
        if (t.closest('.np-elemen-hint')) { S.npTab = 'proyek'; refreshNpUI(); }
      }
    }
  });

  /* ---------- keyboard ---------- */
  window.addEventListener('keydown', e => {
    const t = e.target; const tag = (t && t.tagName || '').toLowerCase();
    const typing = tag === 'input' || tag === 'textarea' || tag === 'select' || (t && t.isContentEditable);
    if (e.key === 'Escape') {
      if (S.sheet) { closeSheet(); return; }
      const mm = $('#homeMenu'); if (mm && !mm.classList.contains('hidden')) { mm.classList.add('hidden'); return; }
      if (S.playing) pause();
      if (typing && t.blur) t.blur();
      return;
    }
    if ((e.ctrlKey || e.metaKey) && !typing) {
      const k = String(e.key || '').toLowerCase();
      if (k === 'z' && !e.shiftKey) { e.preventDefault(); applyHistory(-1); return; }
      if (k === 'y' || (k === 'z' && e.shiftKey)) { e.preventDefault(); applyHistory(1); return; }
      if (k === 'd') { if (S.sel) { e.preventDefault(); duplicateLayer(S.sel); } return; }
    }
    if (typing) return;
    if (e.code === 'Space') { if (tag === 'button') return; e.preventDefault(); togglePlay(); }
    else if (e.key === 'ArrowLeft') { if (tag === 'button') return; e.preventDefault(); seek(S.time - (e.shiftKey ? 5 : 1)); }
    else if (e.key === 'ArrowRight') { if (tag === 'button') return; e.preventDefault(); seek(S.time + (e.shiftKey ? 5 : 1)); }
    else if (e.key === 'Delete' || e.key === 'Backspace') { if (S.sel) { e.preventDefault(); deleteLayer(S.sel); } }
  });

  /* ---------- drag & drop file ---------- */
  window.addEventListener('dragover', e => { e.preventDefault(); });
  window.addEventListener('drop', e => {
    e.preventDefault();
    const files = e.dataTransfer && e.dataTransfer.files;
    if (files && files.length) importFiles(files);
  });

  window.addEventListener('resize', requestResize);
  window.addEventListener('beforeunload', e => { if (S.rendering) { e.preventDefault(); e.returnValue = ''; } });

  window.addEventListener('message', ev => {
    const d = ev.data; if (!d || typeof d !== 'object') return;
    if (d.type === 'nus-alight-config') { adoptCfg(d.url, d.token); }
    else if (d.type === 'nus-alight-ping') { try { if (ev.source) ev.source.postMessage({ type: 'nus-alight-pong' }, '*'); } catch (e) { /* ignore */ } }
  });
}

function init() {
  pullBoot();
  const presetOpts = PRESETS.map(p => '<option value="' + E(p.id) + '">' + E(p.name) + (p.id === '5mb' ? ' ★' : '') + '</option>').join('');
  const ps = $('#presetSel'), xs = $('#xmlPreset');
  if (ps) { ps.innerHTML = presetOpts; ps.value = '5mb'; }
  if (xs) { xs.innerHTML = presetOpts; xs.value = '5mb'; }
  ensureRendererRef();
  renderHome();
  renderSettings();
  renderAddPane(S.addTab);
  renderFx();
  attachEvents();
  S.history = []; S.histIdx = -1;
  commit('Awal');
  setView('home');
  resizeStage();
  refreshAll();
  if (window.ResizeObserver) { try { S.ro = new ResizeObserver(() => { requestResize(); }); const sa = $('.stage-area'); if (sa) S.ro.observe(sa); } catch (e) { /* ignore */ } }
  aiLog('Editor Alight Motion (ChatNUS) siap. Impor video/foto/audio, atau tulis instruksi di kotak AI lalu klik "Edit dengan AI".', 'info');
  aiLog('Mode AI: combo ChatNUS lewat server (/api/alight/ai) · cadangan: perencana lokal di browser.', 'info');
  aiLog('Tools: 1080×1920 · drag layer di kanvas · semua proses edit & render tercatat di log ini.', 'info');
  api('/api/alight/status').then(st => {
    if (!st) return;
    S.status = st;
    aiLog('Server: ' + (Array.isArray(st.presets) ? st.presets.length : 0) + ' preset · engine XML Rust native: ' +
      (st.native && st.native.available ? 'tersedia (' + st.native.binary + ')' : 'belum dibangun — memakai engine TypeScript') +
      ' · combo: ' + ((st.combos && st.combos.length) ? st.combos.join(', ') : 'belum ada (pakai ALIGHT_AI_KEY / OPENAI_API_KEY bila diisi)'), 'info');
    syncSettingsUI();
  }).catch(() => { aiLog('⚠ Tidak dapat membaca /api/alight/status — periksa koneksi ke server ChatNUS.', 'warn'); });
  try { if (window.parent && window.parent !== window) window.parent.postMessage({ type: 'nus-alight-ready' }, '*'); } catch (e) { /* ignore */ }
}

if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init); else init();
