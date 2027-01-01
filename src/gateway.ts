import crypto from 'node:crypto';
import { open } from './store';
import { Req, Res, send, readBody, bearer, safeEq, mask, errMsg, cors } from './util';
import { clog } from './logs';
import * as quota from './quota';
import * as saver from './tokensaver';
import * as skills from './skills';
import { agentRun } from './terminal';
import { which, winBash, wslHas } from './platform';
import { stripAnsi } from './util';
import * as meter from './meter';
import { museChat, museHasUsableAccounts, museErrorInfo, museDefaultModel } from './muse';

export interface Provider { base: string; keys: string[]; managed?: boolean }
export interface Entry { p?: string; m?: string; a?: string }
export interface Combo { name: string; models: Entry[]; strategy?: 'fallback' | 'round' | 'fusion'; judge?: Entry; skills?: string[] | boolean; managed?: boolean }
interface AgentCfg { cmd: string; cwd?: string; env?: Record<string, string> }
export interface State {
  providers: Record<string, Provider>; keys: string[]; combos: Combo[];
  adapters: Record<string, { on?: boolean; models: Entry[] }>; saver: saver.SaverCfg;
  agents: Record<string, AgentCfg>; managedKeys: string[]; settings: { injectSkills: boolean }; appKey?: string;
}
export const gw = open<State>('gateway.json', { providers: {}, keys: [], combos: [], adapters: {}, saver: {}, agents: {}, managedKeys: [], settings: { injectSkills: false } });
const S = (): State => gw.data;
const RR: Record<string, number> = {};
const kid = (k: string): string => crypto.createHash('sha256').update(k).digest('hex').slice(0, 8);

/** Sinkron dari antarmuka web (kompatibel): item buatan API (managed) tetap dipertahankan. */
export function sync(b: any): void {
  const s = S(), man = (o: Record<string, Provider>) => Object.fromEntries(Object.entries(o).filter(([, v]) => v.managed));
  s.providers = { ...(b.providers || {}), ...man(s.providers) };
  s.keys = [...new Set([...(b.keys || []), ...s.managedKeys])];
  s.combos = [...(b.combos || []), ...s.combos.filter(c => c.managed && !(b.combos || []).some((x: Combo) => x.name === c.name))];
  s.adapters = b.adapters || {}; s.saver = b.saver || {}; s.agents = b.agents || {};
  gw.save();
}
/** Tampilan aman: key provider TIDAK pernah dikirim utuh. */
export function view() {
  const s = S();
  return {
    providers: Object.fromEntries(Object.entries(s.providers).map(([id, p]) => [id, { base: p.base, managed: !!p.managed, keys: p.keys.map((k, i) => ({ i, id: kid(k), masked: mask(k) })) }])),
    apiKeys: s.keys.map(k => ({ id: kid(k), masked: mask(k), managed: s.managedKeys.includes(k) })),
    combos: s.combos, adapters: s.adapters, saver: s.saver, agents: Object.fromEntries(Object.entries(s.agents).map(([id, a]) => [id, { cmd: a.cmd, cwd: a.cwd || '', env: Object.keys(a.env || {}) }])),
    settings: s.settings
  };
}
/** Base URL lokal (localhost / IP privat): API key opsional karena server lokal biasanya tanpa autentikasi. */
export const isLocalBase = (base: string): boolean => {
  try {
    const h = new URL(base).hostname;
    return h === 'localhost' || h === '::1' || h === '[::1]' || h === '0.0.0.0' || /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(h);
  } catch { return false; }
};
export function setProvider(id: string, base: string, key?: string): string | null {
  if (!/^[\w.-]{1,40}$/.test(id)) return 'ID provider tidak valid';
  if (base && !/^https?:\/\//i.test(base)) return 'Base URL harus diawali http:// atau https://';
  const p = (S().providers[id] = S().providers[id] || { base: base || '', keys: [], managed: true });
  if (base) p.base = base.replace(/\/+$/, '');
  // Base lokal tanpa key: simpan penanda 'local' agar tetap bisa dipakai
  const k = key || (isLocalBase(base) ? 'local' : '');
  if (k && !p.keys.includes(k)) p.keys.push(k);
  p.managed = true; gw.save(); return null;
}
export const delProviderKey = (id: string, i: number): boolean => { const p = S().providers[id]; if (!p || !p.keys[i]) return false; p.keys.splice(i, 1); gw.save(); return true; };
export const delProvider = (id: string): boolean => { if (!S().providers[id]) return false; delete S().providers[id]; gw.save(); return true; };
/** Key nus-… khusus aplikasi (koneksi 9Router otomatis): dibuat sekali, tidak perlu diisi manual. */
export function appKey(): string {
  const s = S();
  if (!s.appKey || !s.keys.includes(s.appKey)) { s.appKey = 'nus-' + crypto.randomBytes(18).toString('hex'); s.keys.push(s.appKey); s.managedKeys.push(s.appKey); gw.save(); }
  return s.appKey;
}
export function newApiKey(): string { const k = 'nus-' + crypto.randomBytes(18).toString('hex'); S().keys.push(k); S().managedKeys.push(k); gw.save(); return k; }
export function delApiKey(id: string): boolean {
  const k = S().keys.find(x => kid(x) === id); if (!k) return false;
  S().keys = S().keys.filter(x => x !== k); S().managedKeys = S().managedKeys.filter(x => x !== k); gw.save(); return true;
}
export function setCombo(c: Combo): string | null {
  if (!c || !/^[\w.-]{1,60}$/.test(c.name || '')) return 'Nama combo tidak valid';
  if (!Array.isArray(c.models)) return 'models harus array';
  const i = S().combos.findIndex(x => x.name === c.name); const n = { ...c, managed: true };
  if (i >= 0) S().combos[i] = n; else S().combos.push(n);
  gw.save(); return null;
}
export const delCombo = (n: string): boolean => { const l = S().combos.length; S().combos = S().combos.filter(c => c.name !== n); gw.save(); return S().combos.length < l; };
export const setSettings = (o: Partial<State['settings']>): void => { Object.assign(S().settings, o); gw.save(); };

const text = (c: any): string => (typeof c === 'string' ? c : Array.isArray(c) ? c.map((x: any) => (x && x.type === 'text' ? x.text : '')).join('\n') : '');
const est = (v: unknown): number => Math.ceil(JSON.stringify(v || '').length / 4);
/** Base URL efektif: Muse AI bisa diarahkan ke gateway/proxy kompatibel OpenAI lewat MUSE_BASE_URL. */
const baseOf = (id: string, base: string): string => ((id === 'muse' && process.env.MUSE_BASE_URL) || base || '').replace(/\/+$/, '');
/** Muse AI memakai model reasoning: sebagian parameter OpenAI ditolak (HTTP 400), jadi dibuang dulu. */
const MUSE_DROP = ['stop', 'logit_bias', 'prediction', 'web_search_options', 'modalities', 'audio', 'verbosity'];
function museTune(body: any): any {
  if (!body || typeof body !== 'object') return body;
  const o: any = { ...body };
  for (const k of MUSE_DROP) delete o[k];
  if (o.n && o.n > 1) o.n = 1;
  if (o.text && typeof o.text === 'object') { delete o.text.format; if (!Object.keys(o.text).length) delete o.text; }
  return o;
}
const tune = (p: string, body: any): any => (p === 'muse' ? museTune(body) : body);

/** Entry combo yang harus lewat pool multi-akun Muse AI (bukan key resmi). */
export function usesMusePool(e: Entry): boolean {
  if (!e || e.a || e.p === 'agent') return false;
  if (e.p === 'muse-pool') return true;
  // Transparan: provider "muse" otomatis memakai pool bila pool punya akun aktif/non-disabled.
  return e.p === 'muse' && museHasUsableAccounts();
}
export interface CallCtx { sessionId?: string; headers?: Record<string, string | string[] | undefined> }

async function callMusePool(e: Entry, body: any, stream: boolean, ctx?: CallCtx): Promise<Response> {
  const model = e.m && e.m !== '*' ? e.m : museDefaultModel();
  try {
    return await museChat({ ...body, stream }, { model, stream, sessionId: ctx?.sessionId, headers: ctx?.headers });
  } catch (er) {
    const info = museErrorInfo(er);
    const err: any = new Error(info.code === 'all_cooldown'
      ? 'muse-pool: ' + info.message + ' (coba lagi dalam ' + info.retryAfterSec + ' dtk)'
      : 'muse-pool: ' + info.message);
    err.code = info.code; err.status = info.status; err.retryAfterSec = info.retryAfterSec; err.until = info.until;
    throw err;
  }
}

async function callAgent(e: Entry, body: any, stream: boolean): Promise<Response> {
  const id0 = e.a || e.m || '', ag = S().agents[id0];
  if (!ag || !ag.cmd) throw new Error('agent ' + id0 + ': belum disinkronkan (buka menu Combo, lalu simpan)');
  const ms: any[] = body.messages || [], sys = ms.filter(m => m.role === 'system').map(m => text(m.content)).join('\n');
  const conv = ms.filter(m => m.role !== 'system'), last = conv.length ? text(conv[conv.length - 1].content) : '';
  const hist = conv.slice(0, -1).map(m => (m.role === 'assistant' ? 'Asisten: ' : 'Pengguna: ') + text(m.content)).join('\n');
  const prompt = [sys && '[Instruksi]\n' + sys, hist && '[Percakapan sebelumnya]\n' + hist, '[Permintaan]\n' + last].filter(Boolean).join('\n\n');
  clog('I', 'combo', 'agent ' + id0 + ' menjalankan permintaan…');
  const t0 = Date.now();
  const bin0 = ag.cmd.trim().split(/\s+/)[0].replace(/^["']|["']$/g, '');
  const wsl = process.platform === 'win32' && !(await which(bin0)) && (await winBash())?.kind === 'wsl' && (await wslHas(bin0));
  const out = stripAnsi(await agentRun(ag.cmd, prompt, ag.cwd, ag.env, wsl)).split('\n').filter(l => !/^\s*[╭╮╰╯┌┐└┘┏┓┗┛╔╗╚╝─━═]{5,}\s*$/.test(l)).join('\n').replace(/\n{3,}/g, '\n\n').trim();
  clog('OK', 'combo', 'agent ' + id0 + ' selesai (' + ((Date.now() - t0) / 1000).toFixed(1) + ' dtk)');
  quota.record('agent:' + id0, id0, 'cli', est(prompt), est(out));
  const id = 'chatcmpl-' + Date.now().toString(36), model = 'agent/' + id0, created = Math.floor(Date.now() / 1000);
  if (!stream) return new Response(JSON.stringify({ id, object: 'chat.completion', created, model, choices: [{ index: 0, message: { role: 'assistant', content: out }, finish_reason: 'stop' }], usage: { prompt_tokens: est(prompt), completion_tokens: est(out), total_tokens: est(prompt) + est(out) } }), { headers: { 'Content-Type': 'application/json' } });
  const ch = (delta: object, fr: string | null) => 'data: ' + JSON.stringify({ id, object: 'chat.completion.chunk', created, model, choices: [{ index: 0, delta, finish_reason: fr }] }) + '\n\n';
  return new Response(ch({ role: 'assistant', content: out }, null) + ch({}, 'stop') + 'data: [DONE]\n\n', { headers: { 'Content-Type': 'text/event-stream' } });
}

async function callOne(e: Entry, body: any, stream: boolean, ctx?: CallCtx): Promise<{ r: Response; p: string; m: string; kid: string }> {
  if (e.a || e.p === 'agent') return { r: await callAgent(e, body, stream), p: 'agent', m: e.a || e.m || '', kid: 'cli' };
  if (usesMusePool(e)) {
    const mp = e.p === 'muse-pool' ? 'muse-pool' : 'muse';
    const mm = e.m && e.m !== '*' ? e.m : museDefaultModel();
    const r = await callMusePool(e, body, stream, ctx);
    const accId = r.headers.get('x-muse-account-id') || 'pool';
    quota.clearCool(mp, 'pool:' + accId);
    return { r, p: mp, m: mm, kid: 'pool:' + accId };
  }
  const p = e.p || '', m = e.m || '', pv = S().providers[p];
  if (!pv || !pv.keys.length) throw new Error(p + ': key belum diisi (menu Endpoint & Key)');
  if (quota.overLimit(p)) throw new Error(p + ': batas harian terlampaui (Quota Tracker)');
  const n = pv.keys.length, s = (RR['k' + p] = ((RR['k' + p] ?? -1) + 1) % n); let last = '';
  // Urutan key: yang sehat dulu. Bila SEMUA sedang istirahat, tetap dicoba (cooldown bisa sudah usang) daripada langsung gagal.
  const all = Array.from({ length: n }, (_, i) => pv.keys[(s + i) % n]);
  let order = all.filter(k => !quota.isCool(p, kid(k)));
  if (!order.length) { order = all; clog('W', 'combo', p + ': semua key sedang istirahat, dicoba lagi sekarang'); }
  for (const key of order) {
    const id = kid(key);
    const ms = Number(process.env.UPSTREAM_TIMEOUT_MS) || 300000;
    const ctl = new AbortController(), tm = setTimeout(() => ctl.abort(), ms);
    try {
      const r = await fetch(baseOf(p, pv.base) + '/chat/completions', { method: 'POST', signal: ctl.signal,
        headers: { 'Content-Type': 'application/json', ...(key && key !== 'local' ? { Authorization: 'Bearer ' + key } : {}) }, body: JSON.stringify({ ...tune(p, body), model: m, stream }) });
      clearTimeout(tm);
      if (r.ok) { quota.clearCool(p, id); return { r, p, m, kid: id }; }
      last = r.status + ' ' + (await r.text()).slice(0, 160);
      quota.record(p, m, id, 0, 0, false);
      clog('W', 'gateway', p + '/' + m + ' → HTTP ' + r.status);
      // 401/402 = key bermasalah (lama); 403 sering hanya "model tidak diizinkan" (singkat); 429 = ikuti Retry-After
      if ([401, 402, 403, 429].includes(r.status)) { quota.cooldown(p, id, Number(r.headers.get('retry-after')) || (r.status === 429 ? 60 : r.status === 403 ? 120 : 600)); continue; }
      if (r.status < 500) break;
    } catch (er) {
      clearTimeout(tm);
      last = (er as any)?.name === 'AbortError' ? 'timeout ' + Math.round(ms / 1000) + ' dtk' : errMsg(er);
      clog('W', 'gateway', p + '/' + m + ' gagal: ' + last);
    }
  }
  throw new Error(p + '/' + m + ' → ' + last);
}


/** Persiapan permintaan: cari combo, terapkan Token Saver & Skill, pilih kumpulan model (vision/audio). */
function prep(body: any): { c: Combo; pool: Entry[] } | { status: number; error: string } {
  const s = S(), c = s.combos.find(x => x.name === body.model);
  if (!c) return { status: 404, error: 'Combo "' + body.model + '" tidak ada. Isi "model" dengan nama combo.' };
  const sv = s.saver || {};
  if (sv.rtk || sv.caveman || sv.ponytail) { const r = saver.apply(body.messages, sv); body.messages = r.messages; saver.record(r.saved, r.orig); }
  if (c.skills || s.settings.injectSkills) {
    const sp = skills.prompt(Array.isArray(c.skills) ? c.skills : true);
    if (sp) body.messages = [{ role: 'system', content: 'Skill aktif:\n' + sp }, ...(body.messages || [])];
  }
  const txt = JSON.stringify(body.messages || ''), ad = s.adapters || {}; let pool = (c.models || []).slice();
  if (/"image_url"/.test(txt) && ad.vision?.on && ad.vision.models.length) pool = ad.vision.models.slice();
  else if (/"input_audio"/.test(txt) && ad.audio?.on && ad.audio.models.length) pool = ad.audio.models.slice();
  if (!pool.length) return { status: 400, error: 'Combo "' + c.name + '" belum punya model' };
  return { c, pool };
}

/** Rencana rute untuk sidecar Go: Node memutuskan (combo, key, kuota); Go hanya mengalirkan data. */
export function plan(auth: string, body: any): Record<string, unknown> {
  const s = S(), key = String(auth || '').replace(/^Bearer\s+/i, '');
  if (!s.keys.some(k => safeEq(k, key))) return { status: 401, error: { message: 'API key salah. Pakai key nus-… dari menu Endpoint & Key.' } };
  const pr = prep(body);
  if ('error' in pr) return { status: pr.status, error: { message: pr.error } };
  const { c } = pr; let pool = pr.pool;
  if (c.strategy === 'fusion' || pool.some(e => e.a || e.p === 'agent' || usesMusePool(e))) return { status: 200, mode: 'node' };
  if (c.strategy === 'round') { const k = (RR[c.name] = ((RR[c.name] ?? -1) + 1) % pool.length); pool = pool.slice(k).concat(pool.slice(0, k)); }
  const targets: { provider: string; model: string; base: string; keys: { key: string; kid: string }[] }[] = [];
  for (const e of pool) {
    const p = e.p || '', pv = s.providers[p];
    if (!pv || !pv.keys.length || quota.overLimit(p)) continue;
    const n = pv.keys.length, st = (RR['k' + p] = ((RR['k' + p] ?? -1) + 1) % n), keys: { key: string; kid: string }[] = [];
    for (let i = 0; i < n; i++) { const k = pv.keys[(st + i) % n], id = kid(k); if (!quota.isCool(p, id)) keys.push({ key: k, kid: id }); }
    if (!keys.length) for (let i = 0; i < n; i++) { const k = pv.keys[(st + i) % n]; keys.push({ key: k, kid: kid(k) }); } // semua istirahat: tetap dicoba
    if (keys.length) targets.push({ provider: p, model: e.m || '', base: baseOf(p, pv.base), keys });
  }
  if (!targets.length) return { status: 502, error: { message: 'Tidak ada target yang bisa dipakai (key kosong, limit harian, atau cooldown).' } };
  const { model: _m, stream: _s, ...rest } = body;
  return { status: 200, mode: 'relay', stream: !!body.stream, pt: est(body.messages), body: targets.some(t => t.provider === 'muse') ? museTune(rest) : rest, targets };
}

/** Panggil model teks lewat combo pertama (atau combo yang diminta), untuk fitur internal seperti AI editor. */
export async function askChat(messages: any[], opts: { model?: string; maxTokens?: number } = {}): Promise<{ text: string; model: string; provider: string }> {
  const s = S(), comboName = String(opts.model || '').trim();
  const combo = (comboName ? s.combos.find(c => c.name === comboName) : null) || (!comboName ? s.combos[0] : null);
  const body: any = { messages, stream: false, ...(opts.maxTokens ? { max_tokens: opts.maxTokens } : {}) };
  if (combo) {
    const pr = prep({ ...body, model: combo.name });
    if ('error' in pr) throw new Error(pr.error);
    let last: unknown = null;
    for (const e of pr.pool) {
      try {
        const x = await callOne(e, { ...body, model: combo.name }, false);
        const j: any = await x.r.json();
        const out = String(j?.choices?.[0]?.message?.content ?? '').replace(/<think>[\s\S]*?(<\/think>|$)/g, '').trim();
        if (out) return { text: out, model: x.m, provider: x.p };
        last = new Error('jawaban model kosong');
      } catch (er) { last = er; }
    }
    throw last instanceof Error ? last : new Error('Semua model combo gagal');
  }
  // Fallback: OpenAI-compatible lewat environment (OPENAI_API_KEY / ALIGHT_AI_*).
  const key = String(process.env.ALIGHT_AI_KEY || process.env.OPENAI_API_KEY || '');
  const base = String(process.env.ALIGHT_AI_BASE || process.env.OPENAI_BASE_URL || 'https://api.openai.com/v1').replace(/\/+$/, '');
  const model = String(process.env.ALIGHT_AI_MODEL || process.env.OPENAI_MODEL || 'gpt-4o-mini');
  if (!key) throw new Error('Belum ada combo/model AI. Buat combo di menu Combo, atau atur OPENAI_API_KEY / ALIGHT_AI_KEY.');
  const r = await fetch(base + '/chat/completions', {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + key },
    body: JSON.stringify({ model, messages, stream: false, ...(opts.maxTokens ? { max_tokens: opts.maxTokens } : {}) })
  });
  if (!r.ok) throw new Error('AI HTTP ' + r.status + ': ' + (await r.text()).slice(0, 240));
  const j: any = await r.json();
  const out = String(j?.choices?.[0]?.message?.content ?? '').replace(/<think>[\s\S]*?(<\/think>|$)/g, '').trim();
  if (!out) throw new Error('Jawaban AI kosong');
  return { text: out, model, provider: 'openai-env' };
}

export async function v1(req: Req, res: Res, url: string): Promise<void> {
  const key = bearer(req), s = S();
  if (!s.keys.some(k => safeEq(k, key))) return send(res, 401, { error: { message: 'API key salah. Pakai key nus-… dari menu Endpoint & Key.' } });
  if (url === '/v1/models') return send(res, 200, { object: 'list', data: s.combos.map(c => ({ id: c.name, object: 'model', owned_by: 'chatnus' })) });
  if (url !== '/v1/chat/completions' || req.method !== 'POST') return send(res, 404, { error: { message: 'Endpoint tidak ada' } });
  const body = await readBody(req), pr = prep(body);
  if ('error' in pr) return send(res, pr.status, { error: { message: pr.error } });
  const c = pr.c; let pool = pr.pool;
  const stream = !!body.stream, pt = est(body.messages);
  const mmHeader = req.headers['x-mmuse-session'];
  const ctx: CallCtx = {
    sessionId: (Array.isArray(mmHeader) ? String(mmHeader[0] || '') : String(mmHeader || '')).trim() || undefined,
    headers: req.headers as Record<string, string | string[] | undefined>
  };

  const out = async (x: { r: Response; p: string; m: string; kid: string }) => {
    if (!stream) {
      const j: any = await x.r.json(), u = j.usage || {}, mid0 = meter.newId(), ct0 = u.completion_tokens ?? meter.estTokens(String(j.choices?.[0]?.message?.content || ''));
      quota.record(x.p, x.m, x.kid, u.prompt_tokens ?? pt, ct0, true);
      meter.begin({ id: mid0, model: x.m, provider: x.p, pt: u.prompt_tokens ?? pt }); meter.end(mid0, u.prompt_tokens ?? pt, ct0, true);
      return send(res, 200, j);
    }
    res.writeHead(200, { ...cors, 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', 'X-Nus-Model': x.p + '/' + x.m, ...(x.kid.startsWith('pool:') ? { 'X-Nus-Pool-Account': x.kid.slice(5) } : {}) });
    let buf = '', u: any = null; const tcn = new meter.TokCounter(), mid = meter.newId();
    meter.begin({ id: mid, model: x.m, provider: x.p, pt });
    for await (const ch of x.r.body as any) {
      res.write(ch); buf += Buffer.from(ch).toString('utf8');
      const ls = buf.split('\n'); buf = ls.pop() || '';
      for (const l of ls) {
        if (!l.startsWith('data:') || l.includes('[DONE]')) continue;
        try { const d = JSON.parse(l.slice(5)); if (d.usage) u = d.usage; tcn.add(d.choices?.[0]?.delta?.content || ''); meter.tick(mid, tcn.total()); } catch { /* potongan */ }
      }
    }
    res.end();
    quota.record(x.p, x.m, x.kid, u?.prompt_tokens ?? pt, u?.completion_tokens ?? tcn.total(), true);
    meter.end(mid, u?.prompt_tokens ?? pt, u?.completion_tokens ?? tcn.total(), true);
  };
  try {
    if (c.strategy === 'round') { const k = (RR[c.name] = ((RR[c.name] ?? -1) + 1) % pool.length); pool = pool.slice(k).concat(pool.slice(0, k)); }
    if (c.strategy === 'fusion' && pool.length > 1) {
      const rs = (await Promise.allSettled(pool.map(async e => { const x = await callOne(e, body, false, ctx), j: any = await x.r.json(), u = j.usage || {}; quota.record(x.p, x.m, x.kid, u.prompt_tokens ?? pt, u.completion_tokens ?? 0, true); return { e, t: j.choices[0].message.content }; })))
        .filter((x): x is PromiseFulfilledResult<{ e: Entry; t: string }> => x.status === 'fulfilled').map(x => x.value);
      if (!rs.length) throw new Error('semua model panel gagal');
      const jd = c.judge || pool[0], note = 'Kamu hakim. Gabungkan jawaban panel berikut menjadi SATU jawaban akhir terbaik: buang yang salah, ambil yang paling akurat dan lengkap. Jangan menyebut panel atau hakim.';
      return await out(await callOne(jd, { ...body, messages: [{ role: 'system', content: note }, ...(body.messages || []), { role: 'user', content: 'Jawaban panel:\n\n' + rs.map((x, i) => '[' + (i + 1) + '] ' + x.e.m + ':\n' + x.t).join('\n\n') }] }, stream, ctx));
    }
    const errs: string[] = [];
    let firstErr: any = null;
    for (const e of pool) {
      try { return await out(await callOne(e, body, stream, ctx)); }
      catch (er) {
        if (!firstErr) firstErr = er;
        errs.push(errMsg(er)); clog('W', 'combo', c.name + ': ' + errMsg(er)); if (res.headersSent) return void res.end();
      }
    }
    if (firstErr && firstErr.code === 'all_cooldown') {
      const ra = Math.max(1, Number(firstErr.retryAfterSec) || 60);
      return send(res, 429, { error: { message: errMsg(firstErr), type: 'muse_pool_all_cooldown', code: 'all_cooldown', retryAfterSec: ra, until: firstErr.until || undefined, detail: errs } }, { 'Retry-After': String(ra) });
    }
    send(res, 502, { error: { message: 'Semua model di combo gagal', detail: errs } });
  } catch (er: any) {
    if (!res.headersSent) {
      if (er && er.code === 'all_cooldown') {
        const ra = Math.max(1, Number(er.retryAfterSec) || 60);
        send(res, 429, { error: { message: errMsg(er), type: 'muse_pool_all_cooldown', code: 'all_cooldown', retryAfterSec: ra, until: er.until || undefined } }, { 'Retry-After': String(ra) });
      } else send(res, 502, { error: { message: errMsg(er) } });
    } else res.end();
  }
}
