/* ChatNUS · Alight Motion — perencana & eksekutor edit AI */
import { EFFECT_TYPES, ANIMS, FILTER_DEFS, uid, clamp, num, evalKeyframes, isColor, projectDuration } from './renderer.js';

export const AI_SYSTEM_PROMPT = [
  'Kamu adalah "Alight Motion AI Editor" di ChatNUS. Tugasmu mengubah proyek video/foto menjadi lebih menarik sesuai instruksi pengguna.',
  'Balas HANYA dengan SATU objek JSON valid (tanpa markdown, tanpa teks lain) dengan bentuk:',
  '{"reply":"penjelasan singkat dalam bahasa Indonesia","ops":[ ...operasi... ]}',
  '',
  'Daftar operasi yang diizinkan (field "op"):',
  '1. {"op":"add_text","text":"...","x":50,"y":32,"fontSize":96,"color":"#ffffff","fontWeight":900,"align":"center","stroke":"#000000","strokeWidth":0,"textBg":"","anim":"popIn","start":0.2,"end":4,"animDur":0.8}',
  '2. {"op":"add_shape","shape":"rect|ellipse|circle|triangle|star|line","fill":"#ff3b6d","stroke":"","strokeWidth":0,"x":50,"y":80,"w":36,"h":12,"radius":24,"rotation":0,"opacity":100,"start":0,"end":4,"anim":"slideUp"}',
  '3. {"op":"add_effect","effect":"vignette|grain|glitch|rgb|flash|lightleak|scanline|snow|bokeh|shake","intensity":0.5,"start":0,"end":10}',
  '4. {"op":"remove_effect","effect":"*"|"glitch"}',
  '5. {"op":"add_animation","target":"all"|"visual"|"text"|<layer id>,"anim":"fadeIn|fadeOut|zoomIn|zoomOut|kenburns|slideLeft|slideRight|slideUp|slideDown|popIn|shake|pulse|spin|float","animDur":0.8}',
  '6. {"op":"update_layer","id":"<layer id>","fields":{"x":50,"y":40,"scale":110,"rotation":0,"opacity":100,"start":0,"end":5,"text":"...","fontSize":80,"color":"#fff","fontWeight":800,"align":"center","textBg":"","shape":"rect","fill":"#ff3b6d","w":36,"h":20,"speed":1,"volume":100,"trimStart":0,"anim":"popIn","animDur":0.8,"blend":"screen","fit":"cover"}}',
  '7. {"op":"set_filter","id":"<layer id>"|"visual"|"all","filter":{"brightness":100,"contrast":100,"saturate":100,"grayscale":0,"sepia":0,"hue":0,"blur":0}}',
  '8. {"op":"add_keyframes","id":"<layer id>","prop":"x|y|scale|rotation|opacity","keyframes":[{"t":0,"v":50,"easing":"linear|easeIn|easeOut|easeInOut|easeOutBack"}]}',
  '9. {"op":"clear_keyframes","id":"<layer id>"|"all"}',
  '10. {"op":"set_speed","speed":1.5,"target":"visual"|"all"|<layer id>}',
  '11. {"op":"set_audio","volume":0-100,"target":"audio"|"all"|<layer id>}',
  '12. {"op":"remove_layer","ids":["<layer id>"]}',
  '13. {"op":"set_project","name":"...","width":1080,"height":1920,"fps":30,"duration":10,"background":"#000000"}',
  '',
  'Aturan penting:',
  '- Gunakan HANYA id layer yang ada di ringkasan proyek untuk update_layer/set_filter/add_keyframes/remove_layer. Untuk semua layer visual gunakan target "visual".',
  '- Koordinat x,y adalah persen kanvas (0-100, 50 = tengah). scale dalam persen (100 = normal). fontSize dalam piksel ruang proyek (mis. 72-140 untuk judul di kanvas 1080x1920). w/h adalah persen ukuran proyek.',
  '- Keyframes: t = detik relatif terhadap awal layer (mulai 0), v = nilai properti. Tambahkan keyframes HANYA bila diminta animasi khusus; untuk animasi umum cukup pakai add_animation.',
  '- Jangan mengubah media menjadi kosong; jangan menghapus semua layer kecuali diminta eksplisit.',
  '- Instruksi pengguna bisa bahasa Indonesia atau Inggris. Buat 2-7 operasi yang terasa berdampak dan sinematik.',
  '- reply maksimal 2 kalimat, jelaskan apa yang kamu ubah.'
].join('\n');

function textOf(v) { return v == null ? '' : String(v); }

/** Ringkasan proyek untuk prompt AI (tanpa blob/URL besar). */
export function projectSummary(project) {
  return {
    name: project.name, width: project.width, height: project.height, fps: project.fps,
    duration: projectDuration(project), background: project.background,
    layers: (project.layers || []).map(l => ({
      id: l.id, type: l.type, name: l.name,
      ...(l.type === 'text' ? { text: textOf(l.text).slice(0, 120), fontSize: l.fontSize, color: l.color, anim: l.anim || '' } : {}),
      start: +num(l.start, 0).toFixed(2), end: +num(l.end, 0).toFixed(2),
      x: num(l.x, 50), y: num(l.y, 50), scale: num(l.scale, 100), rotation: num(l.rotation, 0), opacity: num(l.opacity, 100),
      ...(l.anim ? { anim: l.anim } : {}),
      ...(l.hidden ? { hidden: true } : {}),
      ...(l.type === 'video' || l.type === 'image' ? { fit: l.fit || 'cover', speed: num(l.speed, 1) } : {}),
      ...(l.filter && Object.keys(l.filter).some(k => num(l.filter[k], k === 'brightness' || k === 'contrast' || k === 'saturate' ? 100 : 0) !== (k === 'brightness' || k === 'contrast' || k === 'saturate' ? 100 : 0)) ? { filter: l.filter } : {})
    })),
    effects: (project.effects || []).map(e => ({ type: e.type, start: e.start, end: e.end, intensity: e.intensity }))
  };
}

/* ---------------- util normalisasi ---------------- */
const EFFECT_ALIASES = {
  vignette: 'vignette', grain: 'grain', noise: 'grain', filmgrain: 'grain', 'film-grain': 'grain',
  glitch: 'glitch', rgb: 'rgb', rgbsplit: 'rgb', 'rgb-split': 'rgb', chromatic: 'rgb',
  flash: 'flash', strobe: 'flash', lightleak: 'lightleak', 'light-leak': 'lightleak', leak: 'lightleak',
  scanline: 'scanline', scanlines: 'scanline', snow: 'snow', particles: 'snow', partikel: 'snow',
  bokeh: 'bokeh', shake: 'shake', 'camera-shake': 'shake', camerashake: 'shake', guncang: 'shake'
};
const ANIM_ALIASES = { '': '' };
for (const a of ANIMS) { ANIM_ALIASES[a.id.toLowerCase()] = a.id; }
Object.assign(ANIM_ALIASES, {
  fade: 'fadeIn', fadein: 'fadeIn', fadeout: 'fadeOut', zoomin: 'zoomIn', zoomout: 'zoomOut',
  'ken-burns': 'kenburns', kenburn: 'kenburns', kenburns: 'kenburns',
  slideleft: 'slideLeft', slideright: 'slideRight', slideup: 'slideUp', slidedown: 'slideDown',
  slideinleft: 'slideLeft', slideinright: 'slideRight', slideinup: 'slideUp', slideindown: 'slideDown',
  popin: 'popIn', pop: 'popIn', popup: 'popIn', shake: 'shake', pulse: 'pulse', spin: 'spin', rotate: 'spin', float: 'float'
});
function normAnim(v) {
  const t = textOf(v).trim();
  if (!t) return '';
  const k = t.toLowerCase().replace(/[\s_]/g, '-').replace(/-/g, '');
  return ANIM_ALIASES[t.toLowerCase()] ?? ANIM_ALIASES[k] ?? '';
}
function normEffect(v) {
  const k = textOf(v).trim().toLowerCase().replace(/[\s_]+/g, '-');
  return EFFECT_ALIASES[k] || EFFECT_ALIASES[k.replace(/-/g, '')] || null;
}
const LAYER_NUM_KEYS = {
  start: [0, 36000], end: [0, 36000], x: [-200, 300], y: [-200, 300], scale: [1, 2000],
  rotation: [-7200, 7200], opacity: [0, 100], trimStart: [0, 36000], speed: [0.1, 8], volume: [0, 100],
  fontSize: [8, 600], strokeWidth: [0, 60], letterSpacing: [-20, 100], radius: [0, 500], w: [1, 1000], h: [1, 1000], animDur: [0.05, 60]
};
const LAYER_STR_KEYS = ['name', 'text', 'color', 'fontWeight', 'align', 'stroke', 'textBg', 'fill', 'shape', 'anim', 'fit', 'blend', 'fontFamily'];
const FILTER_KEYS = { brightness: [0, 300], contrast: [0, 300], saturate: [0, 400], grayscale: [0, 100], sepia: [0, 100], hue: [-360, 360], blur: [0, 100] };
const KF_PROPS = ['x', 'y', 'scale', 'rotation', 'opacity'];
const KF_RANGE = { x: [-200, 300], y: [-200, 300], scale: [1, 2000], rotation: [-7200, 7200], opacity: [0, 100] };

function findLayer(project, id) {
  if (id == null) return null;
  const s = String(id);
  return (project.layers || []).find(l => l.id === s) || null;
}
function targetsOf(project, target) {
  const t = textOf(target || 'all').toLowerCase();
  const layers = project.layers || [];
  if (t === 'visual' || t === 'media') return layers.filter(l => l.type === 'video' || l.type === 'image');
  if (t === 'text') return layers.filter(l => l.type === 'text');
  if (t === 'audio') return layers.filter(l => l.type === 'audio' || l.type === 'video');
  if (t === 'all' || t === '*') return layers.filter(l => l.type !== 'audio');
  const one = findLayer(project, target);
  if (one) return [one];
  // bisa berupa daftar id dipisah koma
  return t.split(',').map(x => findLayer(project, x.trim())).filter(Boolean);
}
function numIn(v, range) { return clamp(num(v, range[0]), range[0], range[1]); }

/* ---------------- eksekutor operasi ---------------- */
export function applyOp(project, rawOp) {
  if (!rawOp || typeof rawOp !== 'object') return 'op tidak valid';
  let op = textOf(rawOp.op || rawOp.action || rawOp.operation || '').trim();
  const opNames = ['add_text', 'add_shape', 'add_effect', 'remove_effect', 'add_animation', 'update_layer', 'set_filter', 'add_keyframes', 'clear_keyframes', 'set_speed', 'remove_layer', 'set_project', 'set_audio'];
  const SOURCE = { ...rawOp };
  if (!op) {
    const ty = textOf(rawOp.type).toLowerCase().replace(/[\s-]+/g, '_');
    if (opNames.includes(ty)) {
      op = ty;
      // add_effect biasanya memakai type sebagai jenis efek, bukan nama op
      if (ty === 'add_effect') SOURCE.effect = SOURCE.effect || rawOp.effect || rawOp.effectType || rawOp.effect_type || rawOp.name || rawOp.value || 'vignette';
    } else if (rawOp.filter || rawOp.filters) op = 'set_filter';
    else if (rawOp.fields || rawOp.patch || rawOp.layerId || rawOp.layer_id) op = 'update_layer';
    else if (rawOp.anim && rawOp.target) op = 'add_animation';
  }
  op = op.toLowerCase().replace(/[\s-]+/g, '_');
  const alias = { addtext: 'add_text', addshape: 'add_shape', addeffect: 'add_effect', removeeffect: 'remove_effect', addanimation: 'add_animation', updatelayer: 'update_layer', setfilter: 'set_filter', addkeyframes: 'add_keyframes', clearkeyframes: 'clear_keyframes', setspeed: 'set_speed', removelayer: 'remove_layer', setproject: 'set_project', delete_layer: 'remove_layer', remove_layers: 'remove_layer' };
  op = alias[op] || op;
  const P = SOURCE;
  const layers = project.layers || (project.layers = []);
  const dur = projectDuration(project);

  if (op === 'add_text' || op === 'add_shape') {
    const isText = op === 'add_text';
    const s = numIn(P.start, [0, 36000]);
    const e = Math.max(s + 0.2, numIn(P.end !== undefined ? P.end : Math.min(dur, s + 3), [0, 36000]));
    const layer = isText ? {
      id: uid('text'), type: 'text', name: textOf(P.name || textOf(P.text).slice(0, 22) || 'Teks').slice(0, 60),
      text: textOf(P.text !== undefined ? P.text : (P.content !== undefined ? P.content : P.value)).slice(0, 500),
      start: s, end: e, x: numIn(P.x !== undefined ? P.x : 50, [-200, 300]), y: numIn(P.y !== undefined ? P.y : 38, [-200, 300]),
      scale: 100, rotation: numIn(P.rotation !== undefined ? P.rotation : 0, [-7200, 7200]),
      opacity: numIn(P.opacity !== undefined ? P.opacity : 100, [0, 100]), hidden: false, blend: 'source-over',
      w: numIn(P.w !== undefined ? P.w : 86, [1, 1000]),
      fontSize: numIn(P.fontSize !== undefined ? P.fontSize : 96, [8, 600]),
      color: isColor(P.color) ? P.color : '#ffffff', fontWeight: P.fontWeight !== undefined ? String(P.fontWeight).replace(/[^0-9a-zA-Z]/g, '') || '900' : '900',
      align: ['left', 'center', 'right'].includes(P.align) ? P.align : 'center',
      stroke: isColor(P.stroke) ? P.stroke : '', strokeWidth: numIn(P.strokeWidth !== undefined ? P.strokeWidth : 0, [0, 60]),
      textBg: isColor(P.textBg) ? P.textBg : '', letterSpacing: 0,
      anim: normAnim(P.anim !== undefined ? P.anim : 'popIn'), animDur: numIn(P.animDur !== undefined ? P.animDur : 0.7, [0.05, 60]),
      filter: {}, keyframes: {}
    } : {
      id: uid('shape'), type: 'shape', name: textOf(P.name || 'Bentuk').slice(0, 60),
      shape: ['rect', 'ellipse', 'circle', 'triangle', 'star', 'line'].includes(P.shape) ? P.shape : 'rect',
      start: s, end: e, x: numIn(P.x !== undefined ? P.x : 50, [-200, 300]), y: numIn(P.y !== undefined ? P.y : 82, [-200, 300]),
      scale: 100, rotation: numIn(P.rotation !== undefined ? P.rotation : 0, [-7200, 7200]),
      opacity: numIn(P.opacity !== undefined ? P.opacity : 100, [0, 100]), hidden: false, blend: 'source-over',
      w: numIn(P.w !== undefined ? P.w : 38, [1, 1000]), h: numIn(P.h !== undefined ? P.h : 14, [1, 1000]),
      radius: numIn(P.radius !== undefined ? P.radius : 24, [0, 500]),
      fill: isColor(P.fill) ? P.fill : '#ff3b6d', stroke: isColor(P.stroke) ? P.stroke : '', strokeWidth: numIn(P.strokeWidth !== undefined ? P.strokeWidth : 0, [0, 60]),
      anim: normAnim(P.anim !== undefined ? P.anim : 'slideUp'), animDur: numIn(P.animDur !== undefined ? P.animDur : 0.7, [0.05, 60]),
      filter: {}, keyframes: {}
    };
    if (isText && !layer.text) return 'add_text dilewati: teks kosong';
    layers.push(layer);
    return (isText ? 'teks "' + layer.text.slice(0, 32) + '" ditambahkan' : 'bentuk ' + layer.shape + ' ditambahkan') + ' [' + layer.id + ']';
  }

  if (op === 'add_effect') {
    const type = normEffect(P.effect !== undefined ? P.effect : (P.effectType !== undefined ? P.effectType : (P.type !== undefined && P.op ? P.type : (P.name !== undefined ? P.name : P.value))));
    if (!type) return 'efek tidak dikenal: ' + textOf(P.effect || P.type || P.name);
    const s = numIn(P.start !== undefined ? P.start : 0, [0, 36000]);
    const e = Math.max(s + 0.2, numIn(P.end !== undefined ? P.end : Math.max(dur, s + 1), [0, 36000]));
    const ef = { id: uid('ef'), type, start: s, end: e, intensity: numIn(P.intensity !== undefined ? P.intensity : 0.5, [0, 1]) };
    project.effects = Array.isArray(project.effects) ? project.effects : [];
    // hindari duplikat persis
    const dup = project.effects.find(x => x.type === ef.type && Math.abs(x.start - ef.start) < 0.05 && Math.abs(x.end - ef.end) < 0.05);
    if (dup) { dup.intensity = ef.intensity; return 'efek ' + type + ' diperbarui (intensity ' + ef.intensity + ')'; }
    project.effects.push(ef);
    return 'efek ' + type + ' ditambahkan (intensity ' + ef.intensity + ')';
  }

  if (op === 'remove_effect') {
    project.effects = Array.isArray(project.effects) ? project.effects : [];
    const t = textOf(P.effect !== undefined ? P.effect : (P.type !== undefined ? P.type : '*')).toLowerCase();
    const norm = t === '*' || t === 'all' || t === 'semua' || !t ? '*' : normEffect(t);
    const before = project.effects.length;
    project.effects = norm === '*' ? [] : project.effects.filter(e => e.type !== norm);
    return 'efek dihapus: ' + (before - project.effects.length) + ' item';
  }

  if (op === 'add_animation') {
    const anim = normAnim(P.anim !== undefined ? P.anim : (P.animation !== undefined ? P.animation : P.name));
    if (!anim) return 'animasi tidak dikenal: ' + textOf(P.anim || P.animation || P.name);
    const list = targetsOf(project, P.target !== undefined ? P.target : (P.id !== undefined ? P.id : 'all'));
    if (!list.length) return 'tidak ada layer target untuk animasi ' + anim;
    const ad = P.animDur !== undefined ? numIn(P.animDur, [0.05, 60]) : undefined;
    for (const l of list) { l.anim = anim; if (ad !== undefined) l.animDur = ad; }
    return 'animasi ' + anim + ' diterapkan ke ' + list.length + ' layer';
  }

  if (op === 'update_layer') {
    const id = P.id !== undefined ? P.id : (P.layerId !== undefined ? P.layerId : P.layer_id !== undefined ? P.layer_id : P.index);
    const layer = (id === undefined && P.fields) ? null : findLayer(project, id);
    const target = layer || (P.target ? targetsOf(project, P.target)[0] : null);
    if (!target) return 'layer tidak ditemukan: ' + textOf(id !== undefined ? id : P.target);
    const fields = (P.fields && typeof P.fields === 'object') ? { ...P.fields } : (P.patch && typeof P.patch === 'object') ? { ...P.patch } : { ...P };
    delete fields.op; delete fields.id; delete fields.layerId; delete fields.layer_id; delete fields.action;
    const changed = [];
    for (const [k, v] of Object.entries(fields)) {
      if (LAYER_NUM_KEYS[k] !== undefined) {
        target[k] = numIn(v, LAYER_NUM_KEYS[k]); changed.push(k);
      } else if (k === 'anim') {
        const a = v === '' || v === null ? '' : normAnim(v);
        if (a || v === '' || v === null) { target.anim = a; changed.push('anim'); }
      } else if (LAYER_STR_KEYS.includes(k)) {
        if (['color', 'stroke', 'textBg', 'fill'].includes(k)) { if (isColor(v)) { target[k] = v; changed.push(k); } }
        else if (k === 'align') { if (['left', 'center', 'right'].includes(v)) { target[k] = v; changed.push(k); } }
        else if (k === 'shape') { if (['rect', 'ellipse', 'circle', 'triangle', 'star', 'line'].includes(v)) { target[k] = v; changed.push(k); } }
        else if (k === 'fit') { if (['cover', 'contain'].includes(v)) { target[k] = v; changed.push(k); } }
        else if (k === 'fontWeight') { target[k] = String(v).replace(/[^0-9a-zA-Z]/g, '') || '800'; changed.push(k); }
        else if (k === 'fontFamily') { target[k] = String(v).slice(0, 160); changed.push(k); }
        else { target[k] = String(v).slice(0, k === 'text' ? 500 : 80); changed.push(k); }
      } else if (k === 'filter' && v && typeof v === 'object') {
        target.filter = target.filter || {};
        for (const [fk, fv] of Object.entries(v)) if (FILTER_KEYS[fk] !== undefined) { target.filter[fk] = numIn(fv, FILTER_KEYS[fk]); changed.push('filter.' + fk); }
      } else if (k === 'hidden') { target.hidden = !!v; changed.push('hidden'); }
      else if (k === 'keyframes' && v && typeof v === 'object') {
        target.keyframes = target.keyframes || {};
        for (const prop of Object.keys(v)) if (KF_PROPS.includes(prop) && Array.isArray(v[prop])) {
          target.keyframes[prop] = v[prop].filter(x => x && Number.isFinite(Number(x.t)) && Number.isFinite(Number(x.v))).map(x => ({ t: Math.max(0, Number(x.t)), v: numIn(x.v, KF_RANGE[prop]), easing: textOf(x.easing || 'linear') })).sort((a, b) => a.t - b.t);
          changed.push('keyframes.' + prop);
        }
      }
    }
    if (target.start !== undefined && target.end !== undefined && target.end <= target.start) target.end = target.start + 0.2;
    return changed.length ? 'layer ' + target.id + ' diperbarui (' + [...new Set(changed)].join(', ') + ')' : 'tidak ada field yang diubah pada layer ' + target.id;
  }

  if (op === 'set_filter') {
    const list = targetsOf(project, P.id !== undefined ? P.id : (P.target !== undefined ? P.target : 'visual'));
    if (!list.length) return 'tidak ada layer target untuk filter';
    const src = (P.filter && typeof P.filter === 'object') ? P.filter : (P.filters && typeof P.filters === 'object') ? P.filters : P;
    const applied = [];
    for (const l of list) {
      l.filter = l.filter || {};
      for (const [k, v] of Object.entries(src)) {
        if (FILTER_KEYS[k] !== undefined) { l.filter[k] = numIn(v, FILTER_KEYS[k]); applied.push(k); }
      }
    }
    return applied.length ? 'filter ' + [...new Set(applied)].join(', ') + ' diterapkan ke ' + list.length + ' layer' : 'tidak ada filter valid';
  }

  if (op === 'add_keyframes') {
    const layer = findLayer(project, P.id !== undefined ? P.id : P.layerId);
    if (!layer) return 'layer tidak ditemukan untuk keyframes: ' + textOf(P.id || P.layerId);
    const prop = textOf(P.prop || P.property).toLowerCase();
    if (!KF_PROPS.includes(prop)) return 'properti keyframe tidak didukung: ' + prop;
    const raw = Array.isArray(P.keyframes) ? P.keyframes : (Array.isArray(P.frames) ? P.frames : []);
    const list = raw.filter(x => x && Number.isFinite(Number(x.t)) && Number.isFinite(Number(x.v)))
      .map(x => ({ t: Math.max(0, Number(x.t)), v: numIn(x.v, KF_RANGE[prop]), easing: textOf(x.easing || 'linear') })).sort((a, b) => a.t - b.t);
    if (!list.length) return 'keyframes ' + prop + ' kosong/tidak valid';
    layer.keyframes = layer.keyframes || {};
    layer.keyframes[prop] = P.replace === false || P.append ? (layer.keyframes[prop] || []).concat(list).sort((a, b) => a.t - b.t) : list;
    return list.length + ' keyframes ' + prop + ' ditambahkan ke ' + layer.id;
  }

  if (op === 'clear_keyframes') {
    const list = targetsOf(project, P.id !== undefined ? P.id : (P.target !== undefined ? P.target : 'all'));
    for (const l of list) { l.keyframes = {}; }
    return 'keyframes dihapus dari ' + list.length + ' layer';
  }

  if (op === 'set_speed') {
    const speed = numIn(P.speed !== undefined ? P.speed : P.value, [0.1, 8]);
    const list = targetsOf(project, P.target !== undefined ? P.target : (P.id !== undefined ? P.id : 'visual')).filter(l => l.type === 'video' || l.type === 'audio');
    if (!list.length) return 'tidak ada layer video/audio untuk diubah kecepatannya';
    for (const l of list) l.speed = speed;
    return 'kecepatan ' + speed + 'x diterapkan ke ' + list.length + ' layer';
  }

  if (op === 'set_audio') {
    const vol = numIn(P.volume !== undefined ? P.volume : P.value, [0, 100]);
    const list = targetsOf(project, P.target !== undefined ? P.target : (P.id !== undefined ? P.id : 'audio')).filter(l => l.type === 'video' || l.type === 'audio');
    if (!list.length) return 'tidak ada layer audio/video';
    for (const l of list) l.volume = vol;
    return 'volume ' + vol + '% diterapkan ke ' + list.length + ' layer';
  }

  if (op === 'remove_layer') {
    const ids = Array.isArray(P.ids) ? P.ids.map(String) : (P.id !== undefined ? [String(P.id)] : (Array.isArray(P.id) ? P.id.map(String) : []));
    if (!ids.length) return 'remove_layer: ids kosong';
    const before = layers.length;
    project.layers = layers.filter(l => !ids.includes(l.id));
    return 'layer dihapus: ' + (before - project.layers.length);
  }

  if (op === 'set_project') {
    const changes = [];
    if (P.name !== undefined) { project.name = textOf(P.name).slice(0, 80); changes.push('name'); }
    if (P.width !== undefined) { project.width = Math.round(numIn(P.width, [16, 7680])); changes.push('width'); }
    if (P.height !== undefined) { project.height = Math.round(numIn(P.height, [16, 7680])); changes.push('height'); }
    if (P.fps !== undefined) { project.fps = Math.round(numIn(P.fps, [1, 120])); changes.push('fps'); }
    if (P.duration !== undefined) { project.duration = numIn(P.duration, [0.5, 600]); changes.push('duration'); }
    if (P.background !== undefined && isColor(P.background)) { project.background = P.background; changes.push('background'); }
    return changes.length ? 'proyek diubah (' + changes.join(', ') + ')' : 'tidak ada perubahan proyek';
  }

  return 'operasi tidak dikenal: ' + op;
}

/** Terapkan daftar operasi, kembalikan ringkasan hasil untuk log. */
export async function applyOps(project, ops, log, opts = {}) {
  const list = Array.isArray(ops) ? ops : [];
  const results = [];
  let ok = 0, fail = 0;
  for (let i = 0; i < list.length; i++) {
    const op = list[i];
    const name = textOf(op && (op.op || op.action || op.operation || op.type) || 'op');
    if (log) log('  → [' + (i + 1) + '/' + list.length + '] ' + name + '…', 'op');
    let msg;
    try { msg = applyOp(project, op); } catch (e) { msg = 'GAGAL: ' + (e && e.message ? e.message : String(e)); }
    const bad = /tidak dikenal|tidak ditemukan|tidak valid|kosong|GAGAL|tidak ada/i.test(msg);
    if (bad) fail++; else ok++;
    results.push({ op: name, message: msg, ok: !bad });
    if (log) log('     ' + (bad ? '⚠ ' : '✓ ') + msg, bad ? 'warn' : 'ok');
    if (opts.pauseMs) await new Promise(r => setTimeout(r, opts.pauseMs));
  }
  return { ok, fail, results };
}

/* ---------------- fallback: perencana lokal tanpa AI ---------------- */
function extractQuoted(prompt) {
  const m = /["“”'‘’]([^"“”'‘’]{1,100})["“”'‘’]/.exec(prompt) || /(?:teks|text|judul|title|caption|tulisan)\s*[:=]\s*(.{1,80})/i.exec(prompt);
  return m ? m[1].trim() : '';
}
function extractTitleCase(prompt) {
  const m = /(?:berjudul|judulnya|bertuliskan|tulis(?:kan)?)\s+([A-Za-z0-9 !?.,&_-]{2,48})/i.exec(prompt);
  return m ? m[1].trim().replace(/\s+(di|ke|pada|dengan|yang|untuk)$/i, '') : '';
}

/**
 * Perencana heuristik lokal (Indonesia + Inggris) saat AI tidak tersedia.
 * @returns {{reply:string, ops:object[], mode:string}}
 */
export function heuristicPlan(project, prompt) {
  const p = String(prompt || '').toLowerCase();
  const ops = [];
  const notes = [];
  const vis = (project.layers || []).filter(l => (l.type === 'video' || l.type === 'image') && !l.hidden);
  const texts = (project.layers || []).filter(l => l.type === 'text');
  const dur = projectDuration(project);
  const push = (o) => ops.push(o);

  const clearEffects = /hapus\s+(semua\s+)?efek|bersihkan\s+efek|reset\s+efek|remove\s+(all\s+)?effects|no\s+effects/.test(p);
  if (clearEffects) { push({ op: 'remove_effect', effect: '*' }); notes.push('semua efek dihapus'); }

  const removeText = /hapus\s+(semua\s+)?teks|hilangkan\s+teks|remove\s+(all\s+)?text/.test(p);
  if (removeText && texts.length) { push({ op: 'remove_layer', ids: texts.map(t => t.id) }); notes.push('teks dihapus'); }

  // ---- efek visual ----
  if (/sinematik|cinematic|film|bioskop|epik|epic|keren|estetik|aesthetic|kece/.test(p)) {
    if (vis.length) push({ op: 'add_animation', target: 'visual', anim: 'kenburns', animDur: Math.max(1, Math.min(dur, 4)) });
    push({ op: 'add_effect', effect: 'vignette', intensity: 0.38, start: 0, end: dur });
    push({ op: 'add_effect', effect: 'grain', intensity: 0.14, start: 0, end: dur });
    notes.push('look sinematik (Ken Burns + vignette + grain)');
  }
  if (/glitch|rusak|error|retro\s*wave|vhs|distorsi/.test(p)) {
    push({ op: 'add_effect', effect: 'glitch', intensity: 0.62, start: 0, end: dur });
    push({ op: 'add_effect', effect: 'rgb', intensity: 0.5, start: 0, end: dur });
    notes.push('efek glitch + RGB split');
  }
  if (/vintage|retro|jadul|film\s*lama|old\s*school|analog/.test(p)) {
    push({ op: 'add_effect', effect: 'grain', intensity: 0.45, start: 0, end: dur });
    push({ op: 'add_effect', effect: 'vignette', intensity: 0.52, start: 0, end: dur });
    push({ op: 'set_filter', target: 'visual', filter: { sepia: 36, saturate: 86, contrast: 106 } });
    notes.push('tone vintage (grain, vignette, sepia)');
  }
  if (/hitam\s*putih|hitam-putih|black\s*(and|&)\s*white|monokrom|monochrome|\bb\s*&\s*w\b|\bbw\b/.test(p)) {
    push({ op: 'set_filter', target: 'visual', filter: { grayscale: 100, contrast: 112 } });
    notes.push('filter hitam-putih');
  }
  if (/terang|cerah|bright|lebih\s+terang|highlight/.test(p)) {
    push({ op: 'set_filter', target: 'visual', filter: { brightness: 114, contrast: 106 } });
    notes.push('pencahayaan dinaikkan');
  }
  if (/gelap|redup|moody|dark|suram|dramatis/.test(p)) {
    push({ op: 'set_filter', target: 'visual', filter: { brightness: 84, contrast: 116, saturate: 92 } });
    push({ op: 'add_effect', effect: 'vignette', intensity: 0.5, start: 0, end: dur });
    notes.push('tone gelap dramatis');
  }
  if (/vivid|warna\s*(lebih\s*)?(hidup|cerah|kuat|pop)|colorful|saturasi|saturate|vibrant/.test(p)) {
    push({ op: 'set_filter', target: 'visual', filter: { saturate: 145, contrast: 108 } });
    notes.push('warna dibuat lebih vivid');
  }
  if (/blur|buram|fokus\s*latar/.test(p)) {
    push({ op: 'set_filter', target: 'visual', filter: { blur: 4 } });
    notes.push('efek blur lembut');
  }
  if (/salju|snow|partikel|particle|bintang\s*jatuh/.test(p)) { push({ op: 'add_effect', effect: 'snow', intensity: 0.6, start: 0, end: dur }); notes.push('partikel salju'); }
  if (/bokeh|lampu\s*latar|bulat\s*cahaya/.test(p)) { push({ op: 'add_effect', effect: 'bokeh', intensity: 0.5, start: 0, end: dur }); notes.push('bokeh cahaya'); }
  if (/light\s*leak|leak|kebocoran\s*cahaya|cahaya\s*oranye/.test(p)) { push({ op: 'add_effect', effect: 'lightleak', intensity: 0.58, start: 0, end: dur }); notes.push('light leak'); }
  if (/flash|kilat|kedip|blink/.test(p)) { push({ op: 'add_effect', effect: 'flash', intensity: 0.5, start: 0, end: dur }); notes.push('efek flash'); }
  if (/scanline|crt|tv\s*lama|layar\s*retak/.test(p)) { push({ op: 'add_effect', effect: 'scanline', intensity: 0.45, start: 0, end: dur }); notes.push('scanline CRT'); }
  if (/shake|guncang|getar|gempa|bergetar/.test(p)) { push({ op: 'add_effect', effect: 'shake', intensity: 0.5, start: 0, end: dur }); notes.push('camera shake'); }

  // ---- animasi ----
  if (/fade\s*in|muncul\s*perlahan|mengudara|fade-in/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'fadeIn', animDur: 0.9 }); notes.push('fade in'); }
  if (/fade\s*out|menghilang/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'fadeOut', animDur: 0.9 }); notes.push('fade out'); }
  if (/zoom\s*in|perbesar|mendekat|ken\s*burns/.test(p) && vis.length) {
    if (!/sinematik|cinematic/.test(p)) { push({ op: 'add_animation', target: 'visual', anim: /perlahan|slow|halus/.test(p) ? 'kenburns' : 'zoomIn', animDur: 0.9 }); notes.push('zoom in'); }
  }
  if (/zoom\s*out|perkecil|menjauh/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'zoomOut', animDur: 0.9 }); notes.push('zoom out'); }
  if (/slide|geser\s*(dari|ke)|masuk\s*dari/.test(p) && vis.length) {
    const dir = /kanan|right/.test(p) ? 'slideRight' : /atas|top|bawah|bottom/.test(p) && /atas|top/.test(p) ? 'slideDown' : /bawah|bottom/.test(p) ? 'slideUp' : 'slideLeft';
    push({ op: 'add_animation', target: 'visual', anim: dir, animDur: 0.8 }); notes.push('animasi ' + dir);
  }
  if (/pulse|denyut|berdenyut|ketuk/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'pulse', animDur: 0.5 }); notes.push('pulse'); }
  if (/spin|putar|berputar|rotasi/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'spin', animDur: 1 }); notes.push('spin'); }
  if (/float|melayang|mengambang/.test(p) && vis.length) { push({ op: 'add_animation', target: 'visual', anim: 'float', animDur: 0.8 }); notes.push('float'); }

  // ---- kecepatan & audio ----
  if (/percepat|lebih\s*cepat|speed\s*up|fast\s*forward|percepatan/.test(p)) { push({ op: 'set_speed', speed: 1.6, target: 'visual' }); notes.push('kecepatan 1.6×'); }
  if (/perlambat|slow\s*mo|slowmo|lambat|slow\s*motion/.test(p)) { push({ op: 'set_speed', speed: 0.55, target: 'visual' }); notes.push('slow motion 0.55×'); }
  if (/bisukan|bisu|mute|tanpa\s*suara|hilangkan\s*suara/.test(p)) { push({ op: 'set_audio', volume: 0, target: 'audio' }); notes.push('audio dibisukan'); }
  if (/nyalakan\s*suara|volume\s*(maks|penuh|100)|unmute/.test(p)) { push({ op: 'set_audio', volume: 100, target: 'audio' }); notes.push('audio dinyalakan'); }

  // ---- teks ----
  const wantsText = /\bteks\b|\btext\b|judul|title|caption|tulisan|subtitle|kata-kata|quote|kutipan/.test(p);
  if (wantsText && !removeText) {
    let txt = extractQuoted(prompt) || extractTitleCase(prompt);
    if (!txt) txt = /\bsubtitle\b/.test(p) ? 'Subtitle otomatis' : /quote|kutipan/.test(p) ? '"Tetap kreatif ✨"' : 'JUDUL KEREN';
    const mul = /kecil|small|subtitle/.test(p) ? 58 : /besar|big|besar|raksasa|huge/.test(p) ? 132 : 104;
    const yPos = /bawah|bottom/.test(p) ? 80 : /tengah|center/.test(p) ? 50 : 30;
    const col = /kuning|yellow/.test(p) ? '#ffe14d' : /merah|red/.test(p) ? '#ff4d6d' : /biru|blue/.test(p) ? '#4dd8ff' : /hijau|green/.test(p) ? '#4dff9a' : /pink/.test(p) ? '#ff7ad9' : '#ffffff';
    push({
      op: 'add_text', text: txt, x: 50, y: yPos, fontSize: mul, color: col, fontWeight: 900,
      stroke: /tanpa\s*outline|no\s*stroke/.test(p) ? '' : '#000000', strokeWidth: /tanpa\s*outline|no\s*stroke/.test(p) ? 0 : 6,
      textBg: /kotak|latar|background|box/.test(p) ? '#000000cc' : '',
      anim: /slide|geser/.test(p) ? 'slideUp' : /zoom|pop|muncul/.test(p) ? 'popIn' : 'popIn', animDur: 0.7,
      start: Math.min(0.15, Math.max(0, dur - 0.5)), end: Math.min(dur, 4.5), w: 88
    });
    notes.push('teks "' + txt.slice(0, 28) + '" ditambahkan');
  } else if (wantsText && texts.length) {
    for (const t of texts) push({ op: 'add_animation', target: t.id, anim: /slide|geser/.test(p) ? 'slideUp' : 'popIn' });
    notes.push('animasi teks diperbarui');
  } else if (texts.length && /animasi(kan)?\s+teks|teks\s*(bergerak|beranimasi)|gerakkan\s+teks/.test(p)) {
    push({ op: 'add_animation', target: 'text', anim: 'popIn' });
    notes.push('teks dianimasikan');
  }

  // ---- fallback default ----
  if (!ops.length) {
    if (vis.length) {
      push({ op: 'add_animation', target: 'visual', anim: 'kenburns', animDur: Math.max(1, Math.min(dur, 5)) });
      push({ op: 'add_effect', effect: 'vignette', intensity: 0.34, start: 0, end: dur });
      push({ op: 'add_effect', effect: 'grain', intensity: 0.13, start: 0, end: dur });
      push({ op: 'set_filter', target: 'visual', filter: { contrast: 107, saturate: 112 } });
      notes.push('look sinematik default (Ken Burns, vignette, grain, warna sedikit dinaikkan)');
    } else if (!(project.layers || []).length) {
      push({ op: 'add_shape', shape: 'ellipse', fill: '#7c5cff', x: 50, y: 50, w: 46, h: 26, anim: 'pulse', start: 0, end: Math.min(dur, 3) });
      push({ op: 'add_text', text: 'Alight Motion', x: 50, y: 50, fontSize: 92, anim: 'popIn', start: 0.2, end: Math.min(dur, 4) });
      push({ op: 'add_effect', effect: 'bokeh', intensity: 0.45, start: 0, end: dur });
      notes.push('contoh komposisi pembuka ditambahkan (impor video/foto untuk hasil terbaik)');
    }
  }
  const reply = notes.length
    ? 'Mode lokal: ' + notes.join('; ') + '.'
    : 'Tidak ada perubahan yang cocok dengan instruksi. Coba sebutkan efek atau teks yang diinginkan, misalnya "buat sinematik dengan judul \'Petualangan\'".';
  return { reply, ops: ops.slice(0, 14), mode: 'lokal' };
}

/** Parse jawaban AI menjadi {reply, ops}. */
export function parseAiPlan(raw) {
  let t = textOf(raw).trim();
  if (!t) throw new Error('jawaban AI kosong');
  t = t.replace(/<think>[\s\S]*?(<\/think>|$)/g, '').trim();
  const fence = /```(?:json)?\s*([\s\S]*?)```/i.exec(t);
  if (fence) t = fence[1].trim();
  let obj = null;
  try { obj = JSON.parse(t); } catch { /* coba ekstrak */ }
  if (!obj) {
    const a = t.indexOf('{'), b = t.lastIndexOf('}');
    if (a >= 0 && b > a) { try { obj = JSON.parse(t.slice(a, b + 1)); } catch { /* gagal */ } }
  }
  if (!obj && Array.isArray(t)) obj = { ops: t };
  if (!obj && /^\s*\[/.test(t)) { try { const arr = JSON.parse(t); if (Array.isArray(arr)) obj = { ops: arr }; } catch { /* gagal */ } }
  if (!obj || typeof obj !== 'object') throw new Error('jawaban AI bukan JSON yang valid');
  let ops = Array.isArray(obj.ops) ? obj.ops : Array.isArray(obj.operations) ? obj.operations : Array.isArray(obj.actions) ? obj.actions : Array.isArray(obj.plan) ? obj.plan : Array.isArray(obj) ? obj : null;
  if (!ops) throw new Error('JSON AI tidak punya array "ops"');
  ops = ops.filter(x => x && typeof x === 'object').slice(0, 24);
  if (!ops.length) throw new Error('AI tidak menghasilkan operasi edit');
  return { reply: textOf(obj.reply || obj.message || obj.explanation || obj.keterangan || '').trim().slice(0, 600), ops, mode: 'ai' };
}
