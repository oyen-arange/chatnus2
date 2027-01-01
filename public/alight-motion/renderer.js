/* ChatNUS · Alight Motion — engine render kanvas (vanilla ES module, tanpa dependensi) */

export const PRESETS = [
  { id: '5mb', name: 'Preset 5MB', description: 'Target file ≤ 5 MB; bitrate video dihitung otomatis dari durasi.', targetSizeMB: 5, fps: 30, scale: 1, container: 'mp4' },
  { id: '1080p', name: 'Full HD 1080p', description: 'Kualitas tinggi mengikuti resolusi proyek.', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4' },
  { id: '720p', name: 'HD 720p hemat', description: 'Resolusi ±67%, cocok untuk berbagi cepat.', targetSizeMB: 0, fps: 30, scale: 0.6667, container: 'mp4' },
  { id: 'tiktok', name: 'TikTok / Reels 9:16', description: 'Format potret 1080×1920, 30 fps.', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4', aspect: '9:16' },
  { id: 'square', name: 'Instagram 1:1', description: 'Format persegi 1080×1080, 30 fps.', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4', aspect: '1:1' },
  { id: 'xml', name: 'XML Proyek', description: 'Hanya ekspor XML preset (tanpa render video).', targetSizeMB: 0, fps: 30, scale: 1, container: 'xml' }
];

export const EFFECT_TYPES = [
  { id: 'vignette', name: 'Vignette', icon: '◐' },
  { id: 'grain', name: 'Film Grain', icon: '░' },
  { id: 'glitch', name: 'Glitch', icon: '⚡' },
  { id: 'rgb', name: 'RGB Split', icon: '◈' },
  { id: 'flash', name: 'Flash', icon: '✦' },
  { id: 'lightleak', name: 'Light Leak', icon: '☀' },
  { id: 'scanline', name: 'Scanline', icon: '≡' },
  { id: 'snow', name: 'Salju / Partikel', icon: '❄' },
  { id: 'bokeh', name: 'Bokeh', icon: '●' },
  { id: 'shake', name: 'Camera Shake', icon: '〰' }
];

export const ANIMS = [
  { id: '', name: 'Tanpa animasi' },
  { id: 'fadeIn', name: 'Fade In' },
  { id: 'fadeOut', name: 'Fade Out' },
  { id: 'zoomIn', name: 'Zoom In' },
  { id: 'zoomOut', name: 'Zoom Out' },
  { id: 'kenburns', name: 'Ken Burns (sinematik)' },
  { id: 'slideLeft', name: 'Slide dari Kiri' },
  { id: 'slideRight', name: 'Slide dari Kanan' },
  { id: 'slideUp', name: 'Slide dari Bawah' },
  { id: 'slideDown', name: 'Slide dari Atas' },
  { id: 'popIn', name: 'Pop In' },
  { id: 'shake', name: 'Shake' },
  { id: 'pulse', name: 'Pulse' },
  { id: 'spin', name: 'Spin' },
  { id: 'float', name: 'Float' }
];

export const FILTER_DEFS = [
  { key: 'brightness', label: 'Brightness', min: 0, max: 200, def: 100, unit: '%' },
  { key: 'contrast', label: 'Contrast', min: 0, max: 200, def: 100, unit: '%' },
  { key: 'saturate', label: 'Saturasi', min: 0, max: 300, def: 100, unit: '%' },
  { key: 'grayscale', label: 'Hitam-putih', min: 0, max: 100, def: 0, unit: '%' },
  { key: 'sepia', label: 'Sepia', min: 0, max: 100, def: 0, unit: '%' },
  { key: 'hue', label: 'Hue', min: -180, max: 180, def: 0, unit: '°' },
  { key: 'blur', label: 'Blur', min: 0, max: 30, def: 0, unit: 'px' }
];

export const BLEND_MODES = [
  ['source-over', 'Normal'], ['screen', 'Screen'], ['multiply', 'Multiply'], ['overlay', 'Overlay'],
  ['lighten', 'Lighten'], ['darken', 'Darken'], ['lighter', 'Add'], ['soft-light', 'Soft Light'],
  ['color-dodge', 'Color Dodge'], ['difference', 'Difference'], ['hue', 'Hue']
];

export const clamp = (v, a, b) => Math.max(a, Math.min(b, Number.isFinite(+v) ? +v : a));
export const num = (v, d = 0) => { const n = Number(v); return Number.isFinite(n) ? n : d; };
export const uid = (p = 'id') => p + '_' + Math.random().toString(36).slice(2, 9) + Date.now().toString(36).slice(-3);
export const escXml = (v) => String(v == null ? '' : v)
  .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '')
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
export const isColor = (v) => /^#[0-9a-fA-F]{3,8}$/.test(String(v || ''));

const IDENTITY = [0, 0, 1, 1];

/* seeded PRNG (mulberry32) agar efek deterministic per frame */
function rng(seed) {
  let a = (seed >>> 0) || 1;
  return () => {
    a |= 0; a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/* ---------------- keyframes & animasi ---------------- */
const EASE = {
  linear: u => u,
  easein: u => u * u * u,
  easeout: u => 1 - Math.pow(1 - u, 3),
  easeinout: u => (u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2),
  easeoutback: u => { const c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * Math.pow(u - 1, 3) + c1 * Math.pow(u - 1, 2); }
};
function ease(name, u) {
  const k = String(name || 'linear').toLowerCase().replace(/[-_\s]/g, '');
  return (EASE[k] || EASE.linear)(clamp(u, 0, 1));
}
export function evalKeyframes(list, lt, base) {
  if (!Array.isArray(list) || !list.length) return base;
  const arr = list.filter(k => k && Number.isFinite(Number(k.t)) && Number.isFinite(Number(k.v))).sort((a, b) => a.t - b.t);
  if (!arr.length) return base;
  if (lt <= arr[0].t) return Number(arr[0].v);
  if (lt >= arr[arr.length - 1].t) return Number(arr[arr.length - 1].v);
  for (let i = 0; i < arr.length - 1; i++) {
    const a = arr[i], b = arr[i + 1];
    if (lt >= a.t && lt <= b.t) {
      const u = ease(b.easing || a.easing || 'linear', (lt - a.t) / Math.max(1e-6, b.t - a.t));
      return Number(a.v) + (Number(b.v) - Number(a.v)) * u;
    }
  }
  return base;
}

/** Hitung properti efektif layer pada waktu lokal lt (detik). */
export function layerProps(layer, lt) {
  const dur = Math.max(0.05, num(layer.end, 5) - num(layer.start, 0));
  const kf = layer.keyframes || {};
  let x = evalKeyframes(kf.x, lt, num(layer.x, 50));
  let y = evalKeyframes(kf.y, lt, num(layer.y, 50));
  let scale = evalKeyframes(kf.scale, lt, num(layer.scale, 100));
  let rotation = evalKeyframes(kf.rotation, lt, num(layer.rotation, 0));
  let opacity = evalKeyframes(kf.opacity, lt, num(layer.opacity, 100));
  const a = String(layer.anim || '').trim();
  if (a) {
    const ad = clamp(num(layer.animDur, Math.min(0.8, dur * 0.45)), 0.05, dur);
    const u = clamp(lt / ad, 0, 1);
    const eo = ease('easeOut', u);
    const back = ease('easeOutBack', u);
    const tail = clamp((dur - lt) / ad, 0, 1);
    switch (a) {
      case 'fadeIn': opacity *= eo; break;
      case 'fadeOut': opacity *= ease('easeIn', tail); break;
      case 'zoomIn': scale *= 0.55 + 0.45 * eo; opacity *= Math.min(1, u * 2.2); break;
      case 'zoomOut': scale *= 1.18 - 0.18 * eo; opacity *= Math.min(1, u * 2.2); break;
      case 'kenburns': { const p = clamp(lt / dur, 0, 1); scale *= 1 + 0.14 * p; x -= 2.2 * p; y -= 1.2 * p; break; }
      case 'slideLeft': x += -28 * (1 - back); opacity *= Math.min(1, u * 2.5); break;
      case 'slideRight': x += 28 * (1 - back); opacity *= Math.min(1, u * 2.5); break;
      case 'slideUp': y += 24 * (1 - back); opacity *= Math.min(1, u * 2.5); break;
      case 'slideDown': y += -24 * (1 - back); opacity *= Math.min(1, u * 2.5); break;
      case 'popIn': scale *= 0.4 + 0.6 * back; opacity *= Math.min(1, u * 3); break;
      case 'shake': x += Math.sin(lt * 38) * 1.8; y += Math.cos(lt * 31) * 1.4; rotation += Math.sin(lt * 27) * 1.6; break;
      case 'pulse': scale *= 1 + 0.055 * Math.sin((lt / dur) * Math.PI * 2 * 4); break;
      case 'spin': rotation += (lt / dur) * 360; break;
      case 'float': y += Math.sin((lt / dur) * Math.PI * 2 * 2) * 3.5; break;
      default: break;
    }
  }
  return { x, y, scale: Math.max(0.001, scale), rotation, opacity: clamp(opacity, 0, 100) };
}

/* ---------------- media runtime ---------------- */
/** Buat elemen media tersembunyi untuk layer video/gambar/audio. */
export function createMediaForLayer(layer, fileOrUrl, objectUrl = false) {
  const url = objectUrl ? String(fileOrUrl) : URL.createObjectURL(fileOrUrl);
  const kind = layer.type === 'image' ? 'image' : 'video';
  if (kind === 'image') {
    const el = new Image();
    el.decoding = 'async';
    el.src = url;
    return { el, url, kind, width: 0, height: 0, duration: 0 };
  }
  const el = document.createElement('video');
  el.src = url;
  el.preload = 'auto';
  el.playsInline = true;
  el.setAttribute('playsinline', '');
  el.crossOrigin = 'anonymous';
  el.style.display = 'none';
  el.volume = clamp(num(layer.volume, 100) / 100, 0, 1);
  return { el, url, kind: layer.type === 'audio' ? 'audio' : 'video', width: 0, height: 0, duration: 0 };
}

/** Tunggu metadata media siap (untuk impor). */
export function waitMediaReady(rt, timeoutMs = 15000) {
  return new Promise(resolve => {
    const el = rt.el;
    let done = false;
    const fin = () => {
      if (done) return; done = true;
      clearTimeout(tm);
      rt.width = el.videoWidth || el.naturalWidth || el.width || 0;
      rt.height = el.videoHeight || el.naturalHeight || el.height || 0;
      rt.duration = Number.isFinite(el.duration) ? el.duration : 0;
      resolve(rt);
    };
    const tm = setTimeout(fin, timeoutMs);
    if (el.tagName === 'IMG') {
      if (el.complete && el.naturalWidth) fin(); else { el.onload = fin; el.onerror = fin; }
    } else {
      if (el.readyState >= 1) fin(); else { el.onloadedmetadata = fin; el.onerror = fin; }
    }
  });
}

function syncMedia(el, layer, time, active, opts) {
  if (!el) return;
  try {
    const speed = clamp(num(layer.speed, 1), 0.05, 16);
    const trim = Math.max(0, num(layer.trimStart, 0));
    const local = active ? Math.max(0, (time - num(layer.start, 0)) * speed) : 0;
    let target = trim + local;
    const dur = Number.isFinite(el.duration) && el.duration > 0 ? el.duration : 1e9;
    target = clamp(target, 0, Math.max(0, dur - 0.03));
    const vol = clamp(num(layer.volume, 100) / 100, 0, 1);
    el.volume = vol;
    el.playbackRate = clamp(speed, 0.0625, 16);
    const live = opts && opts.playing;
    if (active && live) {
      el.muted = vol <= 0;
      if (el.paused) {
        if (Math.abs(el.currentTime - target) > 0.08) el.currentTime = target;
        const p = el.play(); if (p && p.catch) p.catch(() => {});
      } else if (Math.abs(el.currentTime - target) > 0.35) {
        try { el.currentTime = target; } catch { /* ignore */ }
      }
    } else {
      if (!el.paused) { try { el.pause(); } catch { /* ignore */ } }
      if (Math.abs(el.currentTime - target) > 0.045) { try { el.currentTime = target; } catch { /* ignore */ } }
    }
  } catch { /* media belum siap */ }
}

/* ---------------- renderer ---------------- */
export class Renderer {
  constructor(project, runtime) {
    this.project = project;
    this.runtime = runtime; // Map/obj: layerId -> {el,url,kind}
  }

  /** Gambar satu frame ke ctx (ukuran W×H piksel). */
  draw(ctx, W, H, time, opts = {}) {
    const project = this.project;
    const pw = Math.max(16, num(project.width, 1080)), ph = Math.max(16, num(project.height, 1920));
    const k = Math.max(W / pw, H / ph);
    const ox = (W - pw * k) / 2, oy = (H - ph * k) / 2;

    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = 'source-over';
    ctx.filter = 'none';
    ctx.fillStyle = isColor(project.background) ? project.background : '#000000';
    ctx.fillRect(0, 0, W, H);

    // Camera shake dari efek global: geser seluruh scene sesaat
    const effects = Array.isArray(project.effects) ? project.effects : [];
    const shakeAmt = this._cameraShake(effects, time);
    ctx.translate(ox, oy);
    ctx.scale(k, k);
    if (shakeAmt > 0) {
      const fr = Math.floor(time * 30);
      const r = rng(fr * 7919 + 13);
      ctx.translate((r() - 0.5) * 2 * shakeAmt, (r() - 0.5) * 2 * shakeAmt);
    }

    const layers = Array.isArray(project.layers) ? project.layers : [];
    for (const layer of layers) {
      if (!layer || layer.hidden) continue;
      const start = num(layer.start, 0), end = num(layer.end, start + 5);
      const active = time >= start - 0.0005 && time <= end + 0.0005;
      const rt = this.runtime ? this.runtime[layer.id] : null;
      if (layer.type === 'video' || layer.type === 'audio') {
        if (rt && rt.el) syncMedia(rt.el, layer, time, active, opts);
      }
      if (!active) continue;
      ctx.save();
      try { this._drawLayer(ctx, layer, pw, ph, time, rt, opts); } catch (e) { /* jangan hentikan frame */ }
      ctx.restore();
    }
    ctx.restore();

    // Efek global (overlay) dalam ruang piksel kanvas
    ctx.save();
    for (const ef of effects) {
      if (!ef) continue;
      const s = num(ef.start, 0), e = num(ef.end, Math.max(s + 0.1, num(project.duration, 10)));
      if (time < s - 1e-4 || time > e + 1e-4) continue;
      try { this._drawEffect(ctx, ef, time, W, H); } catch { /* ignore */ }
    }
    ctx.restore();
  }

  _cameraShake(effects, time) {
    let amt = 0;
    for (const ef of effects) {
      if (!ef || (ef.type !== 'shake' && ef.type !== 'camera-shake')) continue;
      const s = num(ef.start, 0), e = num(ef.end, num(this.project.duration, 10));
      if (time < s || time > e) continue;
      amt = Math.max(amt, clamp(num(ef.intensity, 0.5), 0, 1) * 38);
    }
    return amt;
  }

  _drawLayer(ctx, layer, pw, ph, time, rt, opts) {
    const start = num(layer.start, 0), end = num(layer.end, start + 5);
    const lt = time - start, dur = Math.max(0.05, end - start);
    const p = layerProps(layer, lt);
    ctx.translate(pw * p.x / 100, ph * p.y / 100);
    if (p.rotation) ctx.rotate(p.rotation * Math.PI / 180);
    ctx.scale(p.scale / 100, p.scale / 100);
    if (layer.flipX) ctx.scale(-1, 1);
    if (layer.flipY) ctx.scale(1, -1);
    ctx.globalAlpha = clamp(p.opacity / 100, 0, 1);
    const blend = String(layer.blend || 'source-over');
    ctx.globalCompositeOperation = /^[a-z-]+$/.test(blend) ? blend : 'source-over';
    const f = layer.filter || {};
    const parts = [];
    if (num(f.brightness, 100) !== 100) parts.push('brightness(' + clamp(num(f.brightness, 100), 0, 300) + '%)');
    if (num(f.contrast, 100) !== 100) parts.push('contrast(' + clamp(num(f.contrast, 100), 0, 300) + '%)');
    if (num(f.saturate, 100) !== 100) parts.push('saturate(' + clamp(num(f.saturate, 100), 0, 400) + '%)');
    if (num(f.grayscale, 0) > 0) parts.push('grayscale(' + clamp(num(f.grayscale, 0), 0, 100) + '%)');
    if (num(f.sepia, 0) > 0) parts.push('sepia(' + clamp(num(f.sepia, 0), 0, 100) + '%)');
    if (num(f.hue, 0) !== 0) parts.push('hue-rotate(' + clamp(num(f.hue, 0), -360, 360) + 'deg)');
    if (num(f.blur, 0) > 0) parts.push('blur(' + clamp(num(f.blur, 0), 0, 100) + 'px)');
    if (parts.length) ctx.filter = parts.join(' ');

    const type = layer.type || 'video';
    if (type === 'video' || type === 'image') {
      this._drawVisual(ctx, layer, pw, ph, rt);
    } else if (type === 'text') {
      this._drawText(ctx, layer, pw, ph, lt, dur);
    } else if (type === 'shape') {
      this._drawShape(ctx, layer, pw, ph);
    }
    // audio tidak menggambar apa pun
  }

  _drawVisual(ctx, layer, pw, ph, rt) {
    const el = rt && rt.el;
    const bw = pw * clamp(num(layer.w, 100), 1, 1000) / 100;
    const bh = ph * clamp(num(layer.h, 100), 1, 1000) / 100;
    const fit = layer.fit === 'contain' ? 'contain' : 'cover';
    let iw = 0, ih = 0;
    if (el && rt.kind === 'image') { iw = el.naturalWidth || el.width || 0; ih = el.naturalHeight || el.height || 0; }
    else if (el) { iw = el.videoWidth || 0; ih = el.videoHeight || 0; }

    if (!el || (rt.kind !== 'image' && el.readyState < 2) || !iw || !ih) {
      // Placeholder sebelum media siap
      ctx.save();
      ctx.fillStyle = 'rgba(255,255,255,.06)';
      ctx.strokeStyle = 'rgba(255,255,255,.16)';
      ctx.lineWidth = 2;
      this._roundRect(ctx, -bw / 2, -bh / 2, bw, bh, 14);
      ctx.fill(); ctx.stroke();
      ctx.fillStyle = 'rgba(255,255,255,.55)';
      ctx.font = '600 ' + Math.round(Math.min(pw, ph) * 0.04) + 'px sans-serif';
      ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      ctx.fillText((layer.type === 'image' ? '🖼 ' : '🎬 ') + (layer.name || 'Media'), 0, 0);
      ctx.restore();
      return;
    }
    try {
      if (fit === 'cover') {
        const boxAspect = bw / bh, srcAspect = iw / ih;
        let sw = iw, sh = ih, sx = 0, sy = 0;
        if (srcAspect > boxAspect) { sw = ih * boxAspect; sx = (iw - sw) / 2; }
        else { sh = iw / boxAspect; sy = (ih - sh) / 2; }
        ctx.drawImage(el, sx, sy, sw, sh, -bw / 2, -bh / 2, bw, bh);
      } else {
        const s = Math.min(bw / iw, bh / ih), dw = iw * s, dh = ih * s;
        ctx.drawImage(el, -dw / 2, -dh / 2, dw, dh);
      }
    } catch { /* frame belum siap */ }
  }

  _roundRect(ctx, x, y, w, h, r) {
    const rr = Math.max(0, Math.min(r, Math.abs(w) / 2, Math.abs(h) / 2));
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y); ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
    ctx.lineTo(x + w, y + h - rr); ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
    ctx.lineTo(x + rr, y + h); ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
    ctx.lineTo(x, y + rr); ctx.quadraticCurveTo(x, y, x + rr, y);
    ctx.closePath();
  }

  _drawText(ctx, layer, pw, ph, lt, dur) {
    const raw = String(layer.text == null ? '' : layer.text);
    if (!raw) return;
    const fs = clamp(num(layer.fontSize, 72), 8, 600);
    const weight = String(layer.fontWeight || 800).replace(/[^0-9a-zA-Z]/g, '') || '800';
    const family = String(layer.fontFamily || "'Segoe UI', Inter, system-ui, sans-serif");
    const align = ['left', 'right', 'center'].includes(layer.align) ? layer.align : 'center';
    ctx.font = weight + ' ' + fs + 'px ' + family;
    ctx.textBaseline = 'middle';
    ctx.textAlign = align;
    const maxW = Math.max(50, pw * clamp(num(layer.w, 86), 5, 200) / 100);
    const lineH = fs * 1.16;
    const lines = [];
    for (const para of raw.split(/\r?\n/)) {
      const words = para.split(/\s+/).filter(Boolean);
      if (!words.length) { lines.push(''); continue; }
      let cur = '';
      for (const w of words) {
        const test = cur ? cur + ' ' + w : w;
        if (ctx.measureText(test).width > maxW && cur) { lines.push(cur); cur = w; } else cur = test;
      }
      if (cur) lines.push(cur);
      // kata tunggal sangat panjang: biarkan
    }
    if (!lines.length) return;
    const textW = Math.max(...lines.map(l => ctx.measureText(l).width), 1);
    const boxW = textW + fs * 0.6, boxH = lines.length * lineH + fs * 0.28;
    const bg = String(layer.textBg || '');
    if (isColor(bg)) {
      ctx.save();
      ctx.fillStyle = bg;
      this._roundRect(ctx, -boxW / 2, -boxH / 2, boxW, boxH, fs * 0.22);
      ctx.fill();
      ctx.restore();
    }
    const stroke = String(layer.stroke || '');
    const sw = num(layer.strokeWidth, 0);
    if (stroke && sw > 0) { ctx.strokeStyle = stroke; ctx.lineWidth = sw; ctx.lineJoin = ['round', 'bevel', 'miter'].includes(layer.strokeJoin) ? layer.strokeJoin : 'round'; }
    ctx.fillStyle = isColor(layer.color) ? layer.color : '#ffffff';
    try { if ('letterSpacing' in ctx) ctx.letterSpacing = clamp(num(layer.letterSpacing, 0), -30, 80) + 'px'; } catch { /* ignore */ }
    const originX = align === 'left' ? -maxW / 2 : (align === 'right' ? maxW / 2 : 0);
    const sh = layer.shadow && typeof layer.shadow === 'object' ? layer.shadow : null;
    const hasSh = !!(sh && (num(sh.blur, 0) > 0 || num(sh.x, 0) !== 0 || num(sh.y, 0) !== 0) && isColor(sh.color));
    const onSh = () => { if (hasSh) { ctx.shadowColor = sh.color; ctx.shadowBlur = clamp(num(sh.blur, 12), 0, 120); ctx.shadowOffsetX = clamp(num(sh.x, 0), -120, 120); ctx.shadowOffsetY = clamp(num(sh.y, 4), -120, 120); } };
    const offSh = () => { ctx.shadowColor = 'transparent'; ctx.shadowBlur = 0; ctx.shadowOffsetX = 0; ctx.shadowOffsetY = 0; };
    let y = -(lines.length - 1) * lineH / 2;
    for (const line of lines) {
      if (stroke && sw > 0) { offSh(); try { ctx.strokeText(line, originX, y); } catch { /* ignore */ } }
      onSh(); ctx.fillText(line, originX, y); offSh();
      y += lineH;
    }
    try { if ('letterSpacing' in ctx) ctx.letterSpacing = '0px'; } catch { /* ignore */ }
  }

  _drawShape(ctx, layer, pw, ph) {
    const implied = layer.type === 'shape';
    const bw = pw * clamp(num(layer.w, 30), 0.5, 400) / 100;
    const bh = ph * clamp(num(layer.h, 20), 0.5, 400) / 100;
    const kind = String(layer.shape || 'rect');
    const fill = isColor(layer.fill) ? layer.fill : (kind === 'line' ? '#ffffff' : '#ff3b6d');
    const stroke = isColor(layer.stroke) ? layer.stroke : '';
    const sw = Math.max(0, num(layer.strokeWidth, 0));
    const cap = ['round', 'butt', 'square'].includes(layer.strokeCap) ? layer.strokeCap : 'round';
    const join = ['round', 'bevel', 'miter'].includes(layer.strokeJoin) ? layer.strokeJoin : 'round';
    const poly = (n, rot) => {
      const rx = bw / 2, ry = bh / 2;
      for (let i = 0; i < n; i++) {
        const a = (Math.PI * 2 / n) * i - Math.PI / 2 + (rot || 0);
        const px = Math.cos(a) * rx, py = Math.sin(a) * ry;
        if (i === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py);
      }
      ctx.closePath();
    };
    ctx.beginPath();
    if (kind === 'ellipse' || kind === 'circle') {
      ctx.ellipse(0, 0, bw / 2, bh / 2, 0, 0, Math.PI * 2);
    } else if (kind === 'triangle') {
      ctx.moveTo(0, -bh / 2); ctx.lineTo(bw / 2, bh / 2); ctx.lineTo(-bw / 2, bh / 2); ctx.closePath();
    } else if (kind === 'diamond') {
      ctx.moveTo(0, -bh / 2); ctx.lineTo(bw / 2, 0); ctx.lineTo(0, bh / 2); ctx.lineTo(-bw / 2, 0); ctx.closePath();
    } else if (kind === 'pentagon') {
      poly(5, 0);
    } else if (kind === 'hexagon') {
      poly(6, 0);
    } else if (kind === 'plus') {
      const tx = Math.min(bw, bh) * 0.3, ty = Math.min(bw, bh) * 0.3;
      const x0 = -bw / 2, x1 = bw / 2, y0 = -bh / 2, y1 = bh / 2;
      const hx0 = -tx / 2, hx1 = tx / 2, hy0 = -ty / 2, hy1 = ty / 2;
      ctx.moveTo(hx0, y0); ctx.lineTo(hx1, y0); ctx.lineTo(hx1, hy0); ctx.lineTo(x1, hy0); ctx.lineTo(x1, hy1);
      ctx.lineTo(hx1, hy1); ctx.lineTo(hx1, y1); ctx.lineTo(hx0, y1); ctx.lineTo(hx0, hy1); ctx.lineTo(x0, hy1);
      ctx.lineTo(x0, hy0); ctx.lineTo(hx0, hy0); ctx.closePath();
    } else if (kind === 'ring') {
      ctx.ellipse(0, 0, bw / 2, bh / 2, 0, 0, Math.PI * 2);
      ctx.ellipse(0, 0, bw * 0.29, bh * 0.29, 0, Math.PI * 2, 0, true);
    } else if (kind === 'star') {
      const spikes = 5, outer = Math.min(bw, bh) / 2, inner = outer * 0.45;
      for (let i = 0; i < spikes * 2; i++) {
        const r = i % 2 === 0 ? outer : inner, a = (Math.PI / spikes) * i - Math.PI / 2;
        const px = Math.cos(a) * r * (bw / Math.min(bw, bh) || 1), py = Math.sin(a) * r * (bh / Math.min(bw, bh) || 1);
        if (i === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py);
      }
      ctx.closePath();
    } else if (kind === 'line') {
      ctx.moveTo(-bw / 2, 0); ctx.lineTo(bw / 2, 0);
    } else {
      this._roundRect(ctx, -bw / 2, -bh / 2, bw, bh, num(layer.radius, 12));
    }
    const sh = layer.shadow && typeof layer.shadow === 'object' ? layer.shadow : null;
    const hasSh = !!(sh && (num(sh.blur, 0) > 0 || num(sh.x, 0) !== 0 || num(sh.y, 0) !== 0) && isColor(sh.color));
    const onSh = () => { if (hasSh) { ctx.shadowColor = sh.color; ctx.shadowBlur = clamp(num(sh.blur, 12), 0, 140); ctx.shadowOffsetX = clamp(num(sh.x, 0), -140, 140); ctx.shadowOffsetY = clamp(num(sh.y, 4), -140, 140); } };
    const offSh = () => { ctx.shadowColor = 'transparent'; ctx.shadowBlur = 0; ctx.shadowOffsetX = 0; ctx.shadowOffsetY = 0; };
    if (kind === 'line') {
      ctx.strokeStyle = fill; ctx.lineWidth = Math.max(2, sw || 8); ctx.lineCap = cap; onSh(); ctx.stroke(); offSh();
      if (stroke && sw > 0) { offSh(); ctx.strokeStyle = stroke; ctx.lineWidth = Math.max(1, sw * 0.5); ctx.stroke(); }
    } else {
      ctx.fillStyle = fill; ctx.lineJoin = join; onSh(); ctx.fill(kind === 'ring' ? 'evenodd' : 'nonzero'); offSh();
      if (stroke && sw > 0) { ctx.strokeStyle = stroke; ctx.lineWidth = sw; ctx.lineJoin = join; ctx.stroke(); }
    }
  }

  _intensity(ef) { return clamp(num(ef.intensity, 0.5), 0, 1); }

  _drawEffect(ctx, ef, time, W, H) {
    const type = String(ef.type || '').toLowerCase();
    const I = this._intensity(ef);
    if (I <= 0) return;
    const t = time;
    const frame = Math.floor(t * 30);
    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = 'source-over';

    if (type === 'vignette') {
      const g = ctx.createRadialGradient(W / 2, H / 2, Math.min(W, H) * 0.22, W / 2, H / 2, Math.hypot(W, H) * 0.56);
      g.addColorStop(0, 'rgba(0,0,0,0)');
      g.addColorStop(0.62, 'rgba(0,0,0,' + (0.18 * I).toFixed(3) + ')');
      g.addColorStop(1, 'rgba(0,0,0,' + (0.86 * I).toFixed(3) + ')');
      ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    } else if (type === 'grain' || type === 'noise') {
      const r = rng(frame * 2654435761 + 99);
      const count = Math.min(4200, Math.floor((W * H) / 1500 * (0.35 + I)));
      for (let i = 0; i < count; i++) {
        const x = r() * W, y = r() * H, a = r() * 0.32 * I + 0.03;
        ctx.fillStyle = r() > 0.5 ? 'rgba(255,255,255,' + a.toFixed(3) + ')' : 'rgba(0,0,0,' + a.toFixed(3) + ')';
        const s = r() > 0.86 ? 2 : 1;
        ctx.fillRect(x, y, s, s);
      }
    } else if (type === 'glitch') {
      const r = rng(frame * 7919 + 5);
      const slices = 3 + Math.floor(I * 9);
      for (let i = 0; i < slices; i++) {
        const sy = r() * H, sh = Math.max(2, r() * H * 0.055), dx = (r() - 0.5) * W * 0.11 * I;
        if (r() < 0.72) {
          try { ctx.drawImage(ctx.canvas, 0, sy, W, sh, dx, sy, W, sh); } catch { /* ignore */ }
          if (r() < 0.4) {
            ctx.fillStyle = r() > 0.5 ? 'rgba(255,0,90,' + (0.16 * I).toFixed(3) + ')' : 'rgba(0,220,255,' + (0.16 * I).toFixed(3) + ')';
            ctx.fillRect(dx, sy, W, sh);
          }
        }
      }
      if (rng(frame * 31)() < 0.25 * (0.5 + I)) { ctx.fillStyle = 'rgba(255,255,255,' + (0.14 * I).toFixed(3) + ')'; ctx.fillRect(0, r() * H, W, 1 + r() * 3); }
    } else if (type === 'rgb' || type === 'rgbsplit' || type === 'rgb-split') {
      const off = Math.max(1, W * 0.012 * I * (0.6 + 0.4 * Math.sin(t * 9)));
      ctx.globalCompositeOperation = 'screen';
      ctx.globalAlpha = 0.32 * I;
      try { ctx.drawImage(ctx.canvas, -off, 0); } catch { /* ignore */ }
      ctx.globalAlpha = 0.22 * I;
      try { ctx.drawImage(ctx.canvas, off, 0); } catch { /* ignore */ }
      ctx.globalAlpha = 1; ctx.globalCompositeOperation = 'source-over';
      const g = ctx.createLinearGradient(0, 0, W, 0);
      g.addColorStop(0, 'rgba(255,0,60,' + (0.12 * I).toFixed(3) + ')');
      g.addColorStop(0.5, 'rgba(0,0,0,0)');
      g.addColorStop(1, 'rgba(0,180,255,' + (0.12 * I).toFixed(3) + ')');
      ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    } else if (type === 'flash') {
      const pulse = Math.pow(Math.max(0, Math.sin(t * Math.PI * 2.2)), 3);
      ctx.fillStyle = 'rgba(255,255,255,' + ((0.06 + 0.58 * pulse) * I).toFixed(3) + ')';
      ctx.fillRect(0, 0, W, H);
    } else if (type === 'lightleak') {
      const px = W * (0.78 + 0.12 * Math.sin(t * 0.8)), py = H * (0.16 + 0.08 * Math.cos(t * 0.6));
      const R = Math.hypot(W, H) * 0.62;
      const g = ctx.createRadialGradient(px, py, 0, px, py, R);
      g.addColorStop(0, 'rgba(255,170,80,' + (0.62 * I).toFixed(3) + ')');
      g.addColorStop(0.4, 'rgba(255,70,120,' + (0.3 * I).toFixed(3) + ')');
      g.addColorStop(1, 'rgba(255,0,80,0)');
      ctx.globalCompositeOperation = 'screen';
      ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    } else if (type === 'scanline') {
      const step = Math.max(2, Math.round(H / 300));
      ctx.fillStyle = 'rgba(0,0,0,' + (0.26 * I).toFixed(3) + ')';
      for (let y = 0; y < H; y += step) ctx.fillRect(0, y, W, Math.max(1, step * 0.42));
      const by = ((t * 0.35) % 1) * H;
      const g = ctx.createLinearGradient(0, by - H * 0.08, 0, by + H * 0.08);
      g.addColorStop(0, 'rgba(255,255,255,0)'); g.addColorStop(0.5, 'rgba(255,255,255,' + (0.08 * I).toFixed(3) + ')'); g.addColorStop(1, 'rgba(255,255,255,0)');
      ctx.fillStyle = g; ctx.fillRect(0, by - H * 0.08, W, H * 0.16);
    } else if (type === 'snow') {
      const r = rng(frame * 17 + 3);
      const n = Math.floor(40 + 100 * I);
      for (let i = 0; i < n; i++) {
        const seed = r();
        const sp = 0.05 + r() * 0.12;
        const x = ((r() * W + Math.sin(t * 1.3 + i) * 14) % W + W) % W;
        const y = ((seed * H + t * H * sp) % H + H) % H;
        const rad = (1 + r() * 2.5) * (H / 1080 + 0.4);
        ctx.fillStyle = 'rgba(255,255,255,' + ((0.35 + r() * 0.55) * I).toFixed(3) + ')';
        ctx.beginPath(); ctx.arc(x, y, rad, 0, Math.PI * 2); ctx.fill();
      }
    } else if (type === 'bokeh') {
      const r = rng(frame * 11 + 7);
      ctx.globalCompositeOperation = 'screen';
      const n = 10 + Math.floor(14 * I);
      for (let i = 0; i < n; i++) {
        const bx = r() * W, by = r() * H, rad = (W * 0.03) + r() * W * 0.09;
        const dx = bx + Math.sin(t * 0.4 + i) * W * 0.03, dy = by + Math.cos(t * 0.33 + i * 1.7) * H * 0.03;
        const g = ctx.createRadialGradient(dx, dy, 0, dx, dy, rad);
        const hue = Math.floor(r() * 60) + (i % 3 === 0 ? 180 : 20);
        g.addColorStop(0, 'hsla(' + hue + ',90%,70%,' + (0.34 * I).toFixed(3) + ')');
        g.addColorStop(0.65, 'hsla(' + hue + ',90%,65%,' + (0.12 * I).toFixed(3) + ')');
        g.addColorStop(1, 'hsla(' + hue + ',90%,60%,0)');
        ctx.fillStyle = g; ctx.beginPath(); ctx.arc(dx, dy, rad, 0, Math.PI * 2); ctx.fill();
      }
    } else if (type === 'shake' || type === 'camera-shake') {
      // ditangani di _cameraShake; beri sedikit vignette dramatis
      const g = ctx.createRadialGradient(W / 2, H / 2, Math.min(W, H) * 0.3, W / 2, H / 2, Math.hypot(W, H) * 0.56);
      g.addColorStop(0, 'rgba(0,0,0,0)'); g.addColorStop(1, 'rgba(0,0,0,' + (0.3 * I).toFixed(3) + ')');
      ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    }
    ctx.restore();
  }
}

/* ---------------- bitrate & XML lokal ---------------- */
export function computeBitrate(durationSec, targetSizeMB = 5, audioKbps = 96, overhead = 0.9) {
  const dur = Math.max(0.5, num(durationSec, 0.5));
  const mb = Math.max(0.1, num(targetSizeMB, 5));
  const targetBytes = Math.round(mb * 1024 * 1024);
  const totalKbps = (targetBytes * 8 * overhead) / dur / 1000;
  const videoKbps = Math.max(120, Math.min(50000, Math.floor(totalKbps - audioKbps)));
  return {
    targetSizeMB: mb, targetBytes, durationSec: dur,
    totalKbps: Math.round(totalKbps), videoKbps, videoBps: videoKbps * 1000,
    audioKbps: Math.max(0, Math.floor(audioKbps)), overhead
  };
}

export function findPreset(id) {
  return PRESETS.find(p => p.id === String(id || '5mb').toLowerCase()) || PRESETS[0];
}

export function projectDuration(project) {
  let maxEnd = 0;
  for (const l of project.layers || []) maxEnd = Math.max(maxEnd, num(l.end, 0));
  return Math.max(0.5, Math.round(Math.max(num(project.duration, 0), maxEnd, 1) * 1000) / 1000);
}

export function summaryForXml(project) {
  return {
    name: project.name, width: project.width, height: project.height, fps: project.fps,
    duration: projectDuration(project), background: project.background,
    layers: (project.layers || []).map(l => ({
      id: l.id, type: l.type, name: l.name, fileName: l.fileName, start: l.start, end: l.end,
      x: l.x, y: l.y, scale: l.scale, rotation: l.rotation, opacity: l.opacity, hidden: l.hidden,
      anim: l.anim, animDur: l.animDur, blend: l.blend,
      trimStart: l.trimStart, speed: l.speed, volume: l.volume, fit: l.fit, w: l.w, h: l.h,
      text: l.text, fontSize: l.fontSize, color: l.color, fontWeight: l.fontWeight, align: l.align,
      stroke: l.stroke, strokeWidth: l.strokeWidth, textBg: l.textBg, letterSpacing: l.letterSpacing,
      shape: l.shape, fill: l.fill, radius: l.radius,
      filter: l.filter, keyframes: l.keyframes
    })),
    effects: (project.effects || []).map(e => ({ type: e.type, start: e.start, end: e.end, intensity: e.intensity }))
  };
}

/** Fallback pembangun XML di browser (sama dengan src/alightxml.ts & engine Rust). */
export function buildXmlLocal(rawProject, presetId = '5mb') {
  const p = rawProject || {};
  const preset = findPreset(presetId);
  const width = Math.round(clamp(num(p.width, 1080), 16, 7680));
  const height = Math.round(clamp(num(p.height, 1920), 16, 7680));
  const fps = Math.round(clamp(num(p.fps, preset.fps || 30), 1, 120));
  const layers = Array.isArray(p.layers) ? p.layers.filter(x => x && typeof x === 'object') : [];
  const effects = Array.isArray(p.effects) ? p.effects.filter(x => x && typeof x === 'object') : [];
  let maxEnd = 0;
  for (const l of layers) maxEnd = Math.max(maxEnd, num(l.end, 0));
  const duration = Math.max(0.1, Math.round(Math.max(num(p.duration, 0), maxEnd, 1) * 1000) / 1000);
  const br = computeBitrate(duration, preset.targetSizeMB || 5, preset.id === '5mb' ? 96 : 128, preset.id === '5mb' ? 0.88 : 0.95);
  const targetBytes = preset.id === '5mb' ? br.targetBytes : 0;
  const name = String(p.name || 'Proyek Alight Motion');
  const bg = isColor(p.background) ? p.background : '#000000';
  const L = [];
  L.push('<?xml version="1.0" encoding="UTF-8"?>');
  L.push('<alightmotion version="1.0" generator="ChatNUS Alight Motion" format="chatnus-alight-xml">');
  L.push('  <project name="' + escXml(name) + '" width="' + width + '" height="' + height + '" fps="' + fps + '" duration="' + duration + '" background="' + escXml(bg) + '">');
  L.push('    <preset id="' + escXml(preset.id) + '" name="' + escXml(preset.name) + '" targetSizeMB="' + (preset.id === '5mb' ? br.targetSizeMB : 0) + '" targetBytes="' + targetBytes + '" videoBitrateKbps="' + br.videoKbps + '" videoBitrateBps="' + br.videoBps + '" audioBitrateKbps="' + br.audioKbps + '" fps="' + fps + '" container="' + escXml(preset.container) + '"' + (preset.aspect ? ' aspect="' + escXml(preset.aspect) + '"' : '') + ' />');
  L.push('    <effects count="' + effects.length + '">');
  for (const ef of effects) L.push('      <effect type="' + escXml(ef.type || 'vignette') + '" start="' + num(ef.start, 0) + '" end="' + num(ef.end, duration) + '" intensity="' + num(ef.intensity, 0.5) + '" />');
  L.push('    </effects>');
  let kfCount = 0;
  L.push('    <layers count="' + layers.length + '">');
  layers.forEach((l, idx) => {
    const type = String(l.type || 'video');
    const start = Math.max(0, num(l.start, 0)), end = Math.max(start + 0.05, num(l.end, duration));
    const attrs = [
      'index="' + idx + '"', 'id="' + escXml(l.id || ('layer_' + idx)) + '"', 'type="' + escXml(type) + '"',
      'name="' + escXml(l.name || (type + ' ' + (idx + 1))) + '"', 'start="' + start + '"', 'end="' + end + '"',
      'x="' + num(l.x, 50) + '"', 'y="' + num(l.y, 50) + '"', 'scale="' + num(l.scale, 100) + '"',
      'rotation="' + num(l.rotation, 0) + '"', 'opacity="' + num(l.opacity, 100) + '"', 'visible="' + (l.hidden ? 'false' : 'true') + '"'
    ];
    if (l.anim) attrs.push('anim="' + escXml(l.anim) + '"');
    if (l.blend && l.blend !== 'source-over') attrs.push('blend="' + escXml(l.blend) + '"');
    L.push('      <layer ' + attrs.join(' ') + '>');
    if (type === 'video' || type === 'audio' || type === 'image') L.push('        <source file="' + escXml(l.fileName || l.name || '') + '" trimStart="' + num(l.trimStart, 0) + '" speed="' + num(l.speed, 1) + '" volume="' + num(l.volume, 100) + '" fit="' + escXml(l.fit || 'cover') + '" w="' + num(l.w, 100) + '" h="' + num(l.h, 100) + '" />');
    if (type === 'text') L.push('        <text content="' + escXml(l.text || '') + '" fontSize="' + num(l.fontSize, 72) + '" color="' + escXml(l.color || '#ffffff') + '" fontWeight="' + escXml(l.fontWeight || 800) + '" align="' + escXml(l.align || 'center') + '" stroke="' + escXml(l.stroke || '') + '" strokeWidth="' + num(l.strokeWidth, 0) + '" background="' + escXml(l.textBg || '') + '" letterSpacing="' + num(l.letterSpacing, 0) + '" />');
    if (type === 'shape') L.push('        <shape kind="' + escXml(l.shape || 'rect') + '" fill="' + escXml(l.fill || '#ff3b6b') + '" stroke="' + escXml(l.stroke || '') + '" strokeWidth="' + num(l.strokeWidth, 0) + '" w="' + num(l.w, 30) + '" h="' + num(l.h, 30) + '" radius="' + num(l.radius, 12) + '" />');
    const f = l.filter && typeof l.filter === 'object' ? l.filter : {};
    const fk = ['brightness', 'contrast', 'saturate', 'blur', 'grayscale', 'sepia', 'hue'];
    if (fk.some(k => f[k] !== undefined)) L.push('        <filter ' + fk.filter(k => f[k] !== undefined).map(k => k + '="' + num(f[k], (k === 'brightness' || k === 'contrast' || k === 'saturate') ? 100 : 0) + '"').join(' ') + ' />');
    const kfs = l.keyframes && typeof l.keyframes === 'object' ? l.keyframes : {};
    const props = Object.keys(kfs).filter(k => Array.isArray(kfs[k]) && kfs[k].length);
    L.push('        <keyframes count="' + props.reduce((n, k) => n + kfs[k].length, 0) + '">');
    for (const prop of props) for (const kf of kfs[prop]) {
      if (!kf || typeof kf !== 'object') continue;
      kfCount++;
      L.push('          <keyframe prop="' + escXml(prop) + '" t="' + num(kf.t, 0) + '" v="' + num(kf.v, 0) + '" easing="' + escXml(kf.easing || 'linear') + '" />');
    }
    L.push('        </keyframes>');
    L.push('      </layer>');
  });
  L.push('    </layers>');
  L.push('  </project>');
  L.push('</alightmotion>');
  const safeName = (name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'alight-project');
  return {
    xml: L.join('\n') + '\n',
    preset,
    bitrate: br,
    stats: { width, height, fps, duration, layers: layers.length, keyframes: kfCount, effects: effects.length, preset: preset.id, videoBitrateKbps: br.videoKbps, targetBytes },
    filename: safeName + (preset.id === '5mb' ? '-preset-5mb' : '-' + preset.id) + '.xml'
  };
}
