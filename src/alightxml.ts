/**
 * Alight Motion (ChatNUS) — util XML proyek, preset 5MB, dan ringkasan proyek untuk AI.
 * Logika yang sama tersedia di engine Rust `alight-motion/native` (dipakai bila biner hasil build ada).
 */
export interface AlightPreset {
  id: string; name: string; description: string;
  targetSizeMB: number; fps: number; scale: number; container: string; aspect?: string;
}

export const ALIGHT_PRESETS: AlightPreset[] = [
  { id: '5mb', name: 'Preset 5MB', description: 'Target ukuran file ≤ 5 MB; bitrate video dihitung otomatis dari durasi.', targetSizeMB: 5, fps: 30, scale: 1, container: 'mp4' },
  { id: '1080p', name: 'Full HD 1080p', description: 'Kualitas tinggi tanpa batas ukuran (mengikuti resolusi proyek).', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4' },
  { id: '720p', name: 'HD 720p hemat', description: 'Resolusi diperkecil ±67%, cocok untuk berbagi cepat.', targetSizeMB: 0, fps: 30, scale: 0.6667, container: 'mp4' },
  { id: 'tiktok', name: 'TikTok / Reels 9:16', description: 'Format potret 1080×1920, 30 fps.', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4', aspect: '9:16' },
  { id: 'square', name: 'Instagram 1:1', description: 'Format persegi 1080×1080, 30 fps.', targetSizeMB: 0, fps: 30, scale: 1, container: 'mp4', aspect: '1:1' },
  { id: 'xml', name: 'XML Proyek', description: 'Hanya ekspor XML preset (tanpa render video).', targetSizeMB: 0, fps: 30, scale: 1, container: 'xml' }
];

export function findPreset(id: string): AlightPreset {
  const k = String(id || '5mb').toLowerCase();
  return ALIGHT_PRESETS.find(p => p.id === k) || ALIGHT_PRESETS[0];
}

export interface BitrateInfo {
  targetSizeMB: number; targetBytes: number; durationSec: number;
  totalKbps: number; videoKbps: number; videoBps: number; audioKbps: number; overhead: number;
}

/** Hitung bitrate video agar hasil mendekati target ukuran (mis. preset 5MB). */
export function computeBitrate(durationSec: number, targetSizeMB = 5, audioKbps = 96, overhead = 0.9): BitrateInfo {
  const dur = Math.max(0.5, Number(durationSec) || 0.5);
  const mb = Math.max(0.1, Number(targetSizeMB) || 5);
  const targetBytes = Math.round(mb * 1024 * 1024);
  const totalKbps = (targetBytes * 8 * overhead) / dur / 1000;
  const videoKbps = Math.max(120, Math.min(50000, Math.floor(totalKbps - audioKbps)));
  return {
    targetSizeMB: mb, targetBytes, durationSec: dur,
    totalKbps: Math.round(totalKbps), videoKbps,
    videoBps: videoKbps * 1000, audioKbps: Math.max(0, Math.floor(audioKbps)), overhead
  };
}

export function xmlEscape(v: unknown): string {
  return String(v == null ? '' : v)
    // buang karakter kontrol yang tidak valid di XML 1.0
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '')
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}
const num = (v: unknown, d = 0): number => { const n = Number(v); return Number.isFinite(n) ? n : d; };
const clamp = (v: number, a: number, b: number): number => Math.max(a, Math.min(b, v));

export interface XmlBuildResult {
  xml: string;
  preset: AlightPreset;
  bitrate: BitrateInfo;
  stats: { width: number; height: number; fps: number; duration: number; layers: number; keyframes: number; effects: number; preset: string; videoBitrateKbps: number; targetBytes: number };
  filename: string;
}

/** Bangun XML proyek bergaya Alight Motion (format preset ChatNUS yang bisa disalin/disimpan). */
export function buildAlightXml(rawProject: any, presetId = '5mb'): XmlBuildResult {
  const p = rawProject && typeof rawProject === 'object' ? rawProject : {};
  const preset = findPreset(presetId);
  const width = Math.round(clamp(num(p.width, 1080), 16, 7680));
  const height = Math.round(clamp(num(p.height, 1920), 16, 7680));
  const fps = Math.round(clamp(num(p.fps, preset.fps || 30), 1, 120));
  const layersIn: any[] = Array.isArray(p.layers) ? p.layers.filter((x: any) => x && typeof x === 'object') : [];
  const effectsIn: any[] = Array.isArray(p.effects) ? p.effects.filter((x: any) => x && typeof x === 'object') : [];
  let maxEnd = 0;
  for (const l of layersIn) maxEnd = Math.max(maxEnd, num(l.end, 0));
  const duration = Math.max(0.1, Math.round(Math.max(num(p.duration, 0), maxEnd, 1) * 1000) / 1000);
  const br = computeBitrate(duration, preset.targetSizeMB || 5, preset.id === '5mb' ? 96 : 128, preset.id === '5mb' ? 0.88 : 0.95);
  const targetBytes = preset.id === '5mb' ? br.targetBytes : 0;
  const name = String(p.name || 'Proyek Alight Motion');
  const background = /^#[0-9a-fA-F]{3,8}$/.test(String(p.background || '')) ? String(p.background) : '#000000';

  const lines: string[] = [];
  lines.push('<?xml version="1.0" encoding="UTF-8"?>');
  lines.push('<alightmotion version="1.0" generator="ChatNUS Alight Motion" format="chatnus-alight-xml">');
  lines.push('  <project name="' + xmlEscape(name) + '" width="' + width + '" height="' + height + '" fps="' + fps +
    '" duration="' + duration + '" background="' + xmlEscape(background) + '">');
  lines.push('    <preset id="' + xmlEscape(preset.id) + '" name="' + xmlEscape(preset.name) +
    '" targetSizeMB="' + (preset.id === '5mb' ? br.targetSizeMB : 0) + '" targetBytes="' + targetBytes +
    '" videoBitrateKbps="' + br.videoKbps + '" videoBitrateBps="' + br.videoBps +
    '" audioBitrateKbps="' + br.audioKbps + '" fps="' + fps + '" container="' + xmlEscape(preset.container) + '"' +
    (preset.aspect ? ' aspect="' + xmlEscape(preset.aspect) + '"' : '') + ' />');

  // Efek tingkat proyek
  lines.push('    <effects count="' + effectsIn.length + '">');
  for (const ef of effectsIn) {
    lines.push('      <effect type="' + xmlEscape(ef.type || 'vignette') + '" start="' + num(ef.start, 0) +
      '" end="' + num(ef.end, duration) + '" intensity="' + num(ef.intensity, 0.5) + '" />');
  }
  lines.push('    </effects>');

  let keyframeCount = 0;
  lines.push('    <layers count="' + layersIn.length + '">');
  layersIn.forEach((l, idx) => {
    const type = String(l.type || 'video');
    const start = Math.max(0, num(l.start, 0));
    const end = Math.max(start + 0.05, num(l.end, duration));
    const attrs: string[] = [
      'index="' + idx + '"',
      'id="' + xmlEscape(l.id || ('layer_' + idx)) + '"',
      'type="' + xmlEscape(type) + '"',
      'name="' + xmlEscape(l.name || (type + ' ' + (idx + 1))) + '"',
      'start="' + start + '"', 'end="' + end + '"',
      'x="' + num(l.x, 50) + '"', 'y="' + num(l.y, 50) + '"',
      'scale="' + num(l.scale, 100) + '"', 'rotation="' + num(l.rotation, 0) + '"',
      'opacity="' + num(l.opacity, 100) + '"',
      'visible="' + (l.hidden ? 'false' : 'true') + '"'
    ];
    if (l.anim) attrs.push('anim="' + xmlEscape(l.anim) + '"');
    if (l.blend && l.blend !== 'source-over') attrs.push('blend="' + xmlEscape(l.blend) + '"');
    lines.push('      <layer ' + attrs.join(' ') + '>');

    if (type === 'video' || type === 'audio' || type === 'image') {
      lines.push('        <source file="' + xmlEscape(l.fileName || l.name || '') + '" trimStart="' + num(l.trimStart, 0) +
        '" speed="' + num(l.speed, 1) + '" volume="' + num(l.volume, 100) + '" fit="' + xmlEscape(l.fit || 'cover') +
        '" w="' + num(l.w, 100) + '" h="' + num(l.h, 100) + '" />');
    }
    if (type === 'text') {
      lines.push('        <text content="' + xmlEscape(l.text || '') + '" fontSize="' + num(l.fontSize, 72) +
        '" color="' + xmlEscape(l.color || '#ffffff') + '" fontWeight="' + xmlEscape(l.fontWeight || 800) +
        '" align="' + xmlEscape(l.align || 'center') + '" stroke="' + xmlEscape(l.stroke || '') +
        '" strokeWidth="' + num(l.strokeWidth, 0) + '" background="' + xmlEscape(l.textBg || '') +
        '" letterSpacing="' + num(l.letterSpacing, 0) + '" />');
    }
    if (type === 'shape') {
      lines.push('        <shape kind="' + xmlEscape(l.shape || 'rect') + '" fill="' + xmlEscape(l.fill || '#ff3b6b') +
        '" stroke="' + xmlEscape(l.stroke || '') + '" strokeWidth="' + num(l.strokeWidth, 0) +
        '" w="' + num(l.w, 30) + '" h="' + num(l.h, 30) + '" radius="' + num(l.radius, 12) + '" />');
    }
    const f = l.filter && typeof l.filter === 'object' ? l.filter : {};
    const fkeys = ['brightness', 'contrast', 'saturate', 'blur', 'grayscale', 'sepia', 'hue'];
    if (fkeys.some(k => f[k] !== undefined)) {
      lines.push('        <filter ' + fkeys.filter(k => f[k] !== undefined).map(k => k + '="' + num(f[k], k === 'brightness' || k === 'contrast' || k === 'saturate' ? 100 : 0) + '"').join(' ') + ' />');
    }
    const kfs = l.keyframes && typeof l.keyframes === 'object' ? l.keyframes : {};
    const kfProps = Object.keys(kfs).filter(k => Array.isArray(kfs[k]) && kfs[k].length);
    lines.push('        <keyframes count="' + kfProps.reduce((n, k) => n + kfs[k].length, 0) + '">');
    for (const prop of kfProps) {
      for (const kf of kfs[prop]) {
        if (!kf || typeof kf !== 'object') continue;
        keyframeCount++;
        lines.push('          <keyframe prop="' + xmlEscape(prop) + '" t="' + num(kf.t, 0) + '" v="' + num(kf.v, 0) + '" easing="' + xmlEscape(kf.easing || 'linear') + '" />');
      }
    }
    lines.push('        </keyframes>');
    lines.push('      </layer>');
  });
  lines.push('    </layers>');
  lines.push('  </project>');
  lines.push('</alightmotion>');

  const safeName = (name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'alight-project');
  return {
    xml: lines.join('\n') + '\n',
    preset, bitrate: br,
    stats: {
      width, height, fps, duration, layers: layersIn.length, keyframes: keyframeCount, effects: effectsIn.length,
      preset: preset.id, videoBitrateKbps: br.videoKbps, targetBytes
    },
    filename: safeName + (preset.id === '5mb' ? '-preset-5mb' : '-' + preset.id) + '.xml'
  };
}

/** Ringkasan proyek untuk prompt AI (tidak mengikutkan blob URL / data besar). */
export function summarizeProject(rawProject: any): Record<string, unknown> {
  const p = rawProject && typeof rawProject === 'object' ? rawProject : {};
  const layers = Array.isArray(p.layers) ? p.layers : [];
  const effects = Array.isArray(p.effects) ? p.effects : [];
  return {
    name: String(p.name || 'Proyek'),
    width: num(p.width, 1080), height: num(p.height, 1920), fps: num(p.fps, 30),
    duration: num(p.duration, 10), background: p.background || '#000000',
    layers: layers.map((l: any, i: number) => ({
      index: i, id: String(l.id || ''), type: String(l.type || 'video'), name: String(l.name || ''),
      start: num(l.start, 0), end: num(l.end, num(p.duration, 10)),
      x: num(l.x, 50), y: num(l.y, 50), scale: num(l.scale, 100), rotation: num(l.rotation, 0), opacity: num(l.opacity, 100),
      ...(l.type === 'text' ? { text: String(l.text || '').slice(0, 300), fontSize: num(l.fontSize, 72), color: l.color || '#ffffff', fontWeight: l.fontWeight || 800 } : {}),
      ...(l.shape ? { shape: l.shape, fill: l.fill, w: num(l.w, 30), h: num(l.h, 30) } : {}),
      ...(l.type === 'video' || l.type === 'audio' ? { trimStart: num(l.trimStart, 0), speed: num(l.speed, 1), volume: num(l.volume, 100) } : {}),
      ...(l.filter && Object.keys(l.filter).length ? { filter: l.filter } : {}),
      ...(l.keyframes && Object.keys(l.keyframes).length ? { keyframes: Object.fromEntries(Object.entries(l.keyframes).map(([k, v]: [string, any]) => [k, Array.isArray(v) ? v.map((x: any) => ({ t: num(x.t, 0), v: num(x.v, 0) })) : []])) } : {}),
      ...(l.anim ? { anim: l.anim } : {})
    })),
    effects: effects.map((e: any) => ({ type: String(e.type || ''), start: num(e.start, 0), end: num(e.end, num(p.duration, 10)), intensity: num(e.intensity, 0.5) }))
  };
}
