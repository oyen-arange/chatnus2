'use strict';
/**
 * ChatNUS — Muse AI multi-account pool (penyimpanan + pemilihan akun + cooldown).
 *
 * File ini sengaja CommonJS tanpa dependensi agar bisa dipakai langsung oleh
 * backend TypeScript (dist/server.js), bridge `multi-account-museai.js`, maupun
 * dijalankan manual di laptop / HP (Termux).
 *
 * Data akun disimpan di `data/muse-pool.json`:
 *   id, label, sessionCookie, authToken, status, tokenUsed, cooldownUntil, ...
 * Backend memakai session cookie / auth token dari bridge, BUKAN API key resmi.
 */
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const DATA_DIR = process.env.MUSE_POOL_DIR || path.join(__dirname, 'data');
const FILE = process.env.MUSE_POOL_FILE || path.join(DATA_DIR, 'muse-pool.json');
const STRATEGIES = ['round-robin', 'least-used', 'auto-fallback'];
const STRATEGY_ALIASES = {
  round: 'round-robin', roundrobin: 'round-robin', 'round-robin': 'round-robin',
  least: 'least-used', leastused: 'least-used', 'least-used': 'least-used',
  fallback: 'auto-fallback', auto: 'auto-fallback', autofallback: 'auto-fallback', 'auto-fallback': 'auto-fallback'
};
const DEFAULT_COOLDOWN = Math.max(5, Number(process.env.MUSE_POOL_DEFAULT_COOLDOWN) || 60);
const MAX_SESSIONS = 500;

const nowMs = () => Date.now();
const log = (level, msg) => {
  const fn = level === 'warn' ? console.warn : console.log;
  fn('[muse-pool] ' + msg);
};
const mask = (v) => {
  const s = String(v || '');
  if (!s) return '';
  if (s.length <= 10) return '••••';
  return s.slice(0, 4) + '…' + s.slice(-4);
};
const str = (v) => (typeof v === 'string' ? v.trim() : v == null ? '' : String(v).trim());
const toInt = (v, d = 0) => { const n = Number(v); return Number.isFinite(n) ? Math.trunc(n) : d; };

function defaults() {
  return {
    version: 1,
    strategy: 'round-robin',
    baseUrl: '',
    defaultModel: process.env.MUSE_POOL_MODEL || 'muse-spark-1.3',
    defaultCooldownSec: DEFAULT_COOLDOWN,
    accounts: [],
    rr: 0,
    sessions: {},
    updatedAt: new Date().toISOString()
  };
}

function normalizeStrategy(v) {
  const k = str(v).toLowerCase().replace(/[\s_]+/g, '-');
  return STRATEGY_ALIASES[k] || STRATEGY_ALIASES[k.replace(/-/g, '')] || null;
}

function normalizeAccount(raw = {}, existing = null) {
  const a = existing ? { ...existing } : {
    id: '', label: '', sessionCookie: '', authToken: '', status: 'active',
    tokenUsed: 0, cooldownUntil: 0, lastUsedAt: 0, lastError: null,
    requests: 0, successes: 0, failures: 0, createdAt: new Date().toISOString()
  };
  if (raw.id !== undefined) a.id = str(raw.id);
  if (raw.label !== undefined) a.label = str(raw.label).slice(0, 80);
  const cookie = raw.sessionCookie !== undefined ? raw.sessionCookie
    : raw.session_cookie !== undefined ? raw.session_cookie
    : raw.cookie !== undefined ? raw.cookie : undefined;
  if (cookie !== undefined) a.sessionCookie = str(cookie);
  const token = raw.authToken !== undefined ? raw.authToken
    : raw.auth_token !== undefined ? raw.auth_token
    : raw.authtoken !== undefined ? raw.authtoken
    : raw.token !== undefined ? raw.token : raw.tokenValue !== undefined ? raw.tokenValue : undefined;
  if (token !== undefined) a.authToken = str(token);
  if (raw.status !== undefined && ['active', 'disabled', 'cooldown', 'error'].includes(str(raw.status))) {
    a.status = str(raw.status);
  }
  if (raw.tokenUsed !== undefined || raw.tokenused !== undefined) {
    a.tokenUsed = Math.max(0, toInt(raw.tokenUsed !== undefined ? raw.tokenUsed : raw.tokenused, a.tokenUsed));
  }
  if (raw.cooldownUntil !== undefined || raw.cooldownuntil !== undefined || raw.cooldown_until !== undefined) {
    const v = raw.cooldownUntil !== undefined ? raw.cooldownUntil
      : raw.cooldownuntil !== undefined ? raw.cooldownuntil : raw.cooldown_until;
    if (typeof v === 'number') a.cooldownUntil = Math.max(0, v);
    else if (v) { const t = Date.parse(v); a.cooldownUntil = Number.isFinite(t) ? t : 0; }
  }
  if (raw.lastError !== undefined) a.lastError = raw.lastError == null ? null : str(raw.lastError).slice(0, 300);
  if (raw.requests !== undefined) a.requests = Math.max(0, toInt(raw.requests, a.requests));
  if (raw.successes !== undefined) a.successes = Math.max(0, toInt(raw.successes, a.successes));
  if (raw.failures !== undefined) a.failures = Math.max(0, toInt(raw.failures, a.failures));
  return a;
}

let state = null;
let fileLoaded = false;

function normalizeState(raw) {
  const d = defaults();
  const s = { ...d, ...(raw && typeof raw === 'object' ? raw : {}) };
  const st = normalizeStrategy(s.strategy);
  s.strategy = st || d.strategy;
  if (!Array.isArray(s.accounts)) s.accounts = [];
  s.accounts = s.accounts.map(x => normalizeAccount(x)).filter(x => x.id);
  s.defaultCooldownSec = Math.max(5, Math.min(86400, toInt(s.defaultCooldownSec, DEFAULT_COOLDOWN)));
  s.rr = Math.max(0, toInt(s.rr, 0));
  if (!s.sessions || typeof s.sessions !== 'object' || Array.isArray(s.sessions)) s.sessions = {};
  if (typeof s.baseUrl !== 'string') s.baseUrl = '';
  if (typeof s.defaultModel !== 'string' || !s.defaultModel) s.defaultModel = d.defaultModel;
  return s;
}

function save() {
  try {
    state.updatedAt = new Date().toISOString();
    fs.mkdirSync(path.dirname(FILE), { recursive: true });
    const tmp = FILE + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(state, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, FILE);
  } catch (e) {
    log('warn', 'gagal menyimpan ' + FILE + ': ' + (e && e.message ? e.message : e));
  }
}

function load(force = false) {
  if (state && !force) return state;
  fileLoaded = true;
  try {
    const raw = JSON.parse(fs.readFileSync(FILE, 'utf8'));
    state = normalizeState(raw);
  } catch (e) {
    state = defaults();
    if (e && e.code !== 'ENOENT') log('warn', 'config rusak, memakai bawaan: ' + e.message);
  }
  if (!fs.existsSync(FILE)) save();
  return state;
}

function effectiveStatus(a, now = nowMs()) {
  if (a.status === 'disabled') return 'disabled';
  if (a.status === 'error') return 'error';
  if (a.status === 'cooldown' && (a.cooldownUntil || 0) > now) return 'cooldown';
  if ((a.cooldownUntil || 0) > now) return 'cooldown';
  return 'active';
}

function publicAccount(a) {
  const now = nowMs();
  const status = effectiveStatus(a, now);
  const cd = Math.max(0, (a.cooldownUntil || 0) - now);
  return {
    id: a.id,
    label: a.label || a.id,
    status,
    enabled: a.status !== 'disabled',
    tokenUsed: a.tokenUsed || 0,
    requests: a.requests || 0,
    successes: a.successes || 0,
    failures: a.failures || 0,
    cooldownUntil: status === 'cooldown' ? (a.cooldownUntil || 0) : 0,
    cooldownRemainingSec: status === 'cooldown' ? Math.ceil(cd / 1000) : 0,
    hasSessionCookie: !!a.sessionCookie,
    hasAuthToken: !!a.authToken,
    sessionCookieMasked: mask(a.sessionCookie),
    authTokenMasked: mask(a.authToken),
    lastUsedAt: a.lastUsedAt || 0,
    lastError: a.lastError || null,
    createdAt: a.createdAt || null
  };
}

function effectiveBaseUrl() {
  load();
  return str(state.baseUrl) || str(process.env.MUSE_POOL_BASE_URL) || str(process.env.MUSE_BASE_URL) || 'https://api.meta.ai/v1';
}

function view() {
  const s = load();
  const accounts = s.accounts.map(publicAccount);
  const active = accounts.filter(a => a.status === 'active').length;
  const cooling = accounts.filter(a => a.status === 'cooldown').length;
  return {
    strategy: s.strategy,
    strategies: STRATEGIES,
    baseUrl: effectiveBaseUrl(),
    defaultModel: s.defaultModel,
    defaultCooldownSec: s.defaultCooldownSec,
    total: accounts.length,
    active,
    cooling,
    disabled: accounts.filter(a => a.status === 'disabled').length,
    accounts,
    updatedAt: s.updatedAt || null,
    file: 'data/muse-pool.json'
  };
}

function findAccount(id) {
  const s = load();
  return s.accounts.find(a => a.id === str(id)) || null;
}

function checkBaseUrl(url) {
  if (!url) return '';
  try {
    const u = new URL(url);
    if (!/^https?:$/.test(u.protocol)) return '';
  } catch { return ''; }
  return url.replace(/\/+$/, '');
}

function setConfig(patch = {}) {
  const s = load();
  let changed = false;
  if (patch.strategy !== undefined) {
    const st = normalizeStrategy(patch.strategy);
    if (!st) return { error: 'Strategy tidak dikenal. Pilih: ' + STRATEGIES.join(', ') };
    if (s.strategy !== st) { s.strategy = st; changed = true; log('info', 'strategy → ' + st); }
  }
  if (patch.baseUrl !== undefined) {
    const b = str(patch.baseUrl);
    if (b) {
      const ok = checkBaseUrl(b);
      if (!ok) return { error: 'baseUrl harus diawali http:// atau https://' };
      s.baseUrl = ok;
    } else s.baseUrl = '';
    changed = true;
  }
  if (patch.defaultModel !== undefined) {
    const m = str(patch.defaultModel);
    if (!m) return { error: 'defaultModel tidak boleh kosong' };
    s.defaultModel = m; changed = true;
  }
  if (patch.defaultCooldownSec !== undefined) {
    const n = toInt(patch.defaultCooldownSec, s.defaultCooldownSec);
    s.defaultCooldownSec = Math.max(5, Math.min(86400, n)); changed = true;
  }
  if (changed) save();
  return { ok: true, config: view() };
}

function addAccount(raw = {}) {
  const s = load();
  const a = normalizeAccount(raw);
  if (raw.id !== undefined) {
    if (!/^[\w.-]{1,60}$/.test(a.id)) return { error: 'id hanya boleh huruf, angka, titik, minus, garis bawah (maks 60)' };
  } else {
    a.id = 'muse_' + crypto.randomBytes(4).toString('hex');
    while (s.accounts.some(x => x.id === a.id)) a.id = 'muse_' + crypto.randomBytes(4).toString('hex');
  }
  if (s.accounts.some(x => x.id === a.id)) return { error: 'Akun dengan id "' + a.id + '" sudah ada' };
  if (!a.sessionCookie && !a.authToken) return { error: 'Isi sessionCookie (cookie sesi Muse/bridge) atau authToken terlebih dahulu' };
  if (!a.label) a.label = 'Akun ' + (s.accounts.length + 1);
  if (a.cooldownUntil > nowMs() && a.status === 'active') a.status = 'cooldown';
  if (a.status === 'cooldown' && a.cooldownUntil <= nowMs()) { a.status = 'active'; a.cooldownUntil = 0; }
  s.accounts.push(a);
  save();
  log('info', 'akun ditambah: ' + a.id + (a.label ? ' (' + a.label + ')' : '') + ' • total ' + s.accounts.length);
  return { ok: true, account: publicAccount(a) };
}

function updateAccount(id, patch = {}) {
  const s = load();
  const i = s.accounts.findIndex(x => x.id === str(id));
  if (i < 0) return { error: 'Akun tidak ditemukan' };
  const prev = s.accounts[i];
  if (patch.id !== undefined && str(patch.id) !== prev.id) return { error: 'id akun tidak bisa diubah' };
  const a = normalizeAccount(patch, prev);
  if (!a.sessionCookie && !a.authToken) return { error: 'Akun harus punya sessionCookie atau authToken' };
  if (patch.status !== undefined) {
    const st = str(patch.status);
    if (st === 'disabled') { a.status = 'disabled'; a.cooldownUntil = 0; }
    else if (st === 'active' || st === 'enabled') { a.status = 'active'; a.cooldownUntil = 0; a.lastError = null; }
    else if (st === 'cooldown') { a.status = 'cooldown'; if (!a.cooldownUntil) a.cooldownUntil = nowMs() + s.defaultCooldownSec * 1000; }
  }
  s.accounts[i] = a;
  save();
  log('info', 'akun diperbarui: ' + a.id);
  return { ok: true, account: publicAccount(a) };
}

function removeAccount(id) {
  const s = load();
  const i = s.accounts.findIndex(x => x.id === str(id));
  if (i < 0) return { error: 'Akun tidak ditemukan' };
  const [a] = s.accounts.splice(i, 1);
  save();
  log('info', 'akun dihapus: ' + a.id);
  return { ok: true, id: a.id };
}

function resetAccount(id, opts = {}) {
  const s = load();
  const a = findAccount(id);
  if (!a) return { error: 'Akun tidak ditemukan' };
  a.status = 'disabled' === a.status ? 'disabled' : 'active';
  a.cooldownUntil = 0;
  a.lastError = null;
  if (opts.resetUsage) { a.tokenUsed = 0; a.requests = 0; a.successes = 0; a.failures = 0; }
  save();
  log('info', 'akun di-reset: ' + a.id + (opts.resetUsage ? ' (usage direset)' : ' (cooldown & status)'));
  return { ok: true, account: publicAccount(a) };
}

function resetAll(opts = {}) {
  const s = load();
  for (const a of s.accounts) {
    if (a.status !== 'disabled') a.status = 'active';
    a.cooldownUntil = 0; a.lastError = null;
    if (opts.resetUsage) { a.tokenUsed = 0; a.requests = 0; a.successes = 0; a.failures = 0; }
  }
  save();
  log('info', 'semua akun di-reset (' + s.accounts.length + ' akun)');
  return { ok: true, total: s.accounts.length };
}

/** Bersihkan status cooldown yang sudah kedaluwarsa. */
function refreshCooldowns() {
  const s = load();
  let changed = false;
  const now = nowMs();
  for (const a of s.accounts) {
    if (a.status === 'cooldown' && (a.cooldownUntil || 0) <= now) {
      a.status = 'active'; a.cooldownUntil = 0; changed = true;
      log('info', 'cooldown akun ' + a.id + ' selesai → aktif kembali');
    }
  }
  if (changed) save();
  return changed;
}

/** Apakah ada akun yang layak dipakai router (bukan disabled)? */
function hasUsableAccounts() {
  refreshCooldowns();
  const s = load();
  return s.accounts.some(a => a.status !== 'disabled');
}
function accountCount() { return load().accounts.length; }

/**
 * Pilih akun untuk satu permintaan.
 * @returns {{account: object}|{error: string, retryAfterSec?: number, until?: number, accounts?: number}}
 */
function pick(sessionId, excludeIds = []) {
  refreshCooldowns();
  const s = load();
  const now = nowMs();
  const ex = new Set(excludeIds || []);
  const enabled = s.accounts.filter(a => a.status !== 'disabled');
  if (!enabled.length) {
    return { error: s.accounts.length ? 'all_disabled' : 'no_accounts' };
  }
  const active = enabled.filter(a => a.status === 'active' && !ex.has(a.id));
  if (!active.length) {
    const cooling = enabled.filter(a => a.status === 'cooldown');
    if (cooling.length) {
      const until = Math.min(...cooling.map(a => a.cooldownUntil || now));
      return {
        error: 'all_cooldown',
        retryAfterSec: Math.max(1, Math.ceil((until - now) / 1000)),
        until,
        accounts: enabled.length
      };
    }
    return { error: 'all_failed', accounts: enabled.length };
  }
  const idxOf = (a) => s.accounts.indexOf(a);

  if (s.strategy === 'least-used') {
    active.sort((a, b) => (a.tokenUsed || 0) - (b.tokenUsed || 0)
      || (a.lastUsedAt || 0) - (b.lastUsedAt || 0)
      || idxOf(a) - idxOf(b));
    return { account: active[0] };
  }
  if (s.strategy === 'auto-fallback') {
    // Sticky ke akun sesi yang sama selama akun itu aktif, supaya konteks tetap nyambung.
    const sess = sessionId && s.sessions ? s.sessions[sessionId] : null;
    if (sess && sess.accountId) {
      const sticky = active.find(a => a.id === sess.accountId);
      if (sticky) return { account: sticky };
    }
    active.sort((a, b) => idxOf(a) - idxOf(b));
    return { account: active[0] };
  }
  // round-robin
  active.sort((a, b) => idxOf(a) - idxOf(b));
  const idx = Math.abs(toInt(s.rr, 0)) % active.length;
  const chosen = active[idx];
  s.rr = (idx + 1) % 1e9;
  save();
  return { account: chosen };
}

function recordSuccess(id, info = {}) {
  const s = load();
  const a = findAccount(id);
  if (!a) return;
  const tokens = Math.max(0, toInt(info.tokens, 0));
  a.status = a.status === 'disabled' ? 'disabled' : 'active';
  a.cooldownUntil = 0;
  a.lastError = null;
  a.tokenUsed = (a.tokenUsed || 0) + tokens;
  a.requests = (a.requests || 0) + 1;
  a.successes = (a.successes || 0) + 1;
  a.lastUsedAt = nowMs();
  if (info.sessionId) {
    s.sessions[info.sessionId] = { accountId: a.id, updatedAt: nowMs() };
    const keys = Object.keys(s.sessions);
    if (keys.length > MAX_SESSIONS) {
      keys.sort((x, y) => (s.sessions[x].updatedAt || 0) - (s.sessions[y].updatedAt || 0));
      for (const k of keys.slice(0, keys.length - MAX_SESSIONS)) delete s.sessions[k];
    }
  }
  save();
  log('ok', 'akun ' + a.id + ' sukses' + (tokens ? ' • +' + tokens + ' token (total ' + a.tokenUsed + ')' : '') + (info.model ? ' • model ' + info.model : '') + (info.sessionId ? ' • sesi ' + info.sessionId.slice(0, 18) : ''));
}

function recordFailure(id, info = {}) {
  const s = load();
  const a = findAccount(id);
  if (!a) return;
  a.failures = (a.failures || 0) + 1;
  a.lastUsedAt = nowMs();
  a.lastError = info.error ? String(info.error).slice(0, 300) : ('HTTP ' + (info.status || 'error'));
  const sec = Math.max(0, toInt(info.cooldownSec, 0));
  if (sec > 0 && a.status !== 'disabled') {
    a.status = 'cooldown';
    a.cooldownUntil = nowMs() + sec * 1000;
  }
  save();
  log('warn', 'akun ' + a.id + ' gagal' + (info.status ? ' (HTTP ' + info.status + ')' : '') +
    (sec > 0 ? ' → cooldown ' + sec + ' dtk (sampai ' + new Date(a.cooldownUntil).toISOString() + ')' : '') +
    (info.error ? ' • ' + String(info.error).slice(0, 140) : ''));
}

function shareExport(includeSecrets = true) {
  const s = load();
  const accounts = s.accounts.map(a => ({
    id: a.id, label: a.label,
    ...(includeSecrets ? { sessionCookie: a.sessionCookie || '', authToken: a.authToken || '' } : {}),
    status: a.status === 'disabled' ? 'disabled' : 'active',
    tokenUsed: a.tokenUsed || 0
  }));
  log('info', 'ekspor token sharing: ' + accounts.length + ' akun' + (includeSecrets ? ' (dengan rahasia)' : ' (tanpa rahasia)'));
  return { version: 1, type: 'chatnus-muse-pool-share', exportedAt: new Date().toISOString(), strategy: s.strategy, accounts };
}

function shareImport(payload, opts = {}) {
  let data = payload;
  if (typeof data === 'string') { try { data = JSON.parse(data); } catch { return { error: 'JSON share tidak valid' }; } }
  const list = Array.isArray(data) ? data : (data && Array.isArray(data.accounts) ? data.accounts : null);
  if (!list) return { error: 'Format share harus {accounts:[...]} atau array akun' };
  const s = load();
  if (opts.replace) { s.accounts = []; s.sessions = {}; }
  let added = 0, updated = 0, skipped = 0;
  for (const raw of list) {
    if (!raw || typeof raw !== 'object') { skipped++; continue; }
    let id = str(raw.id);
    const existing = id ? s.accounts.find(a => a.id === id) : null;
    if (existing) {
      const merged = normalizeAccount({ ...raw, id }, existing);
      if (raw.sessionCookie !== undefined || raw.authToken !== undefined || raw.token !== undefined || raw.cookie !== undefined) {
        merged.status = existing.status === 'disabled' ? 'disabled' : 'active';
        merged.cooldownUntil = 0; merged.lastError = null;
      }
      Object.assign(existing, merged); updated++;
    } else {
      const acc = normalizeAccount(raw);
      if (!acc.sessionCookie && !acc.authToken) { skipped++; continue; }
      if (!acc.id || !/^[\w.-]{1,60}$/.test(acc.id)) acc.id = 'muse_' + crypto.randomBytes(4).toString('hex');
      while (s.accounts.some(x => x.id === acc.id)) acc.id = 'muse_' + crypto.randomBytes(4).toString('hex');
      if (!acc.label) acc.label = 'Akun ' + (s.accounts.length + 1);
      acc.status = acc.status === 'disabled' ? 'disabled' : 'active';
      acc.cooldownUntil = 0; acc.lastError = null;
      s.accounts.push(acc); added++;
    }
    if (data && data.strategy && !opts.replace) {
      const st = normalizeStrategy(data.strategy);
      if (st) s.strategy = st;
    }
  }
  save();
  log('info', 'impor token sharing: +' + added + ' baru, ' + updated + ' diperbarui, ' + skipped + ' dilewati');
  return { ok: true, added, updated, skipped, total: s.accounts.length, view: view() };
}

function reload() { state = null; load(true); return view(); }

module.exports = {
  FILE,
  STRATEGIES,
  normalizeStrategy,
  load,
  save,
  reload,
  view,
  effectiveBaseUrl,
  hasUsableAccounts,
  accountCount,
  findAccount,
  pick,
  recordSuccess,
  recordFailure,
  refreshCooldowns,
  setConfig,
  addAccount,
  updateAccount,
  removeAccount,
  resetAccount,
  resetAll,
  shareExport,
  shareImport,
  publicAccount
};
