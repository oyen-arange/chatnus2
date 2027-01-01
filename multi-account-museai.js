'use strict';
/**
 * ChatNUS — multi-account-museai.js
 *
 * Bridge/router Muse AI multi-akun yang berjalan otomatis saat `npm start`
 * (di-import oleh backend TypeScript) dan juga bisa dijalankan mandiri:
 *
 *   node multi-account-museai.js            # bridge lokal di 127.0.0.1:8790
 *   MUSE_POOL_PORT=8899 node multi-account-museai.js
 *
 * Fitur:
 *  - round-robin / least-used / auto-fallback (otomatis cooldown + retry akun lain)
 *  - cooldown saat 429/limit (Retry-After dihormati) atau sesi kedaluwarsa
 *  - x-mmuse-session diteruskan ke upstream agar konteks tidak hilang saat ganti akun
 *  - log console berawalan [muse-pool]
 *  - error jelas bila semua akun sedang cooldown
 *  - memakai session cookie / auth token dari bridge, bukan API key resmi
 */
const http = require('node:http');
const crypto = require('node:crypto');
const pool = require('./muse-pool.js');

const DEFAULT_BASE = 'https://api.meta.ai/v1';

class MusePoolError extends Error {
  constructor(code, message, status = 502, extra = {}) {
    super(message);
    this.name = 'MusePoolError';
    this.code = code;
    this.status = status;
    this.retryAfterSec = extra.retryAfterSec || 0;
    this.until = extra.until || 0;
    this.details = extra.details || undefined;
  }
}

const mlog = (level, msg) => {
  const fn = level === 'warn' ? console.warn : console.log;
  fn('[muse-pool] ' + msg);
};

function textOfContent(c) {
  if (typeof c === 'string') return c;
  if (Array.isArray(c)) return c.map(x => (x && x.type === 'text' ? x.text || '' : '')).join('\n');
  return '';
}
function estimateTokens(v) {
  if (v == null) return 0;
  if (Array.isArray(v)) return v.reduce((n, m) => n + estimateTokens(m && m.content) + 4, 0);
  if (typeof v === 'object') return estimateTokens(textOfContent(v.content !== undefined ? v.content : v));
  return Math.ceil(String(v).length / 4);
}
function headerVal(headers, name) {
  if (!headers) return '';
  if (typeof headers.get === 'function') return String(headers.get(name) || '');
  const k = Object.keys(headers).find(x => x.toLowerCase() === name.toLowerCase());
  const v = k ? headers[k] : '';
  return Array.isArray(v) ? String(v[0] || '') : String(v || '');
}

/** Session id stabil: header x-mmuse-session > body > hash percakapan. */
function deriveSessionId(body, headers) {
  const h = headerVal(headers, 'x-mmuse-session').trim();
  if (h) return h.slice(0, 160);
  const b = body || {};
  const fromBody = b.session_id || b.sessionId || (b.metadata && (b.metadata.session_id || b.metadata.sessionId)) || (b.conversation_id || b.conversationId) || '';
  if (fromBody) return String(fromBody).slice(0, 160);
  if (b.user) return String(b.user).slice(0, 160);
  const msgs = Array.isArray(b.messages) ? b.messages : [];
  const firstUser = msgs.find(m => m && m.role === 'user');
  const sys = msgs.find(m => m && m.role === 'system');
  if (firstUser) {
    const seed = (sys ? textOfContent(sys.content) : '') + '|' + textOfContent(firstUser.content);
    return 'auto-' + crypto.createHash('sha256').update(seed).digest('hex').slice(0, 20);
  }
  return 'mmuse-' + crypto.randomBytes(8).toString('hex');
}

function parseRetryAfter(res, bodyText, poolCfg) {
  const ra = headerVal(res && res.headers, 'retry-after');
  const def = Math.max(5, Number(poolCfg && poolCfg.defaultCooldownSec) || 60);
  if (ra) {
    const n = Number(ra);
    if (Number.isFinite(n) && n > 0) return Math.min(86400, Math.ceil(n));
    const t = Date.parse(ra);
    if (Number.isFinite(t)) {
      const s = Math.ceil((t - Date.now()) / 1000);
      if (s > 0) return Math.min(86400, s);
    }
  }
  const txt = String(bodyText || '').toLowerCase();
  if (/per day|daily|harian|quota habis|kuota habis|limit reached for today|daily limit/.test(txt)) return Math.max(def, 900);
  return def;
}

function isLimitText(txt) {
  return /rate[\s_-]*limit|too many requests|quota|limit|batas pemakaian|kredit habis|credits? exhausted|usage limit/i.test(String(txt || ''));
}

function upstreamUrl(base) {
  const b = String(base || '').replace(/\/+$/, '');
  return /\/chat\/completions$/i.test(b) ? b : b + '/chat/completions';
}

function upstreamHeaders(account, opts = {}) {
  const h = {
    'Content-Type': 'application/json',
    'Accept': opts.stream ? 'text/event-stream' : 'application/json',
    'User-Agent': 'ChatNUS-MusePool/2.1'
  };
  // Teruskan header x-mmuse-* lain dari klien (mis. x-mmuse-bridge, x-mmuse-client)
  if (opts.headers) {
    for (const k of Object.keys(opts.headers)) {
      if (/^x-mmuse-/i.test(k) && k.toLowerCase() !== 'x-mmuse-session') h[k] = headerVal(opts.headers, k);
    }
  }
  h['x-mmuse-session'] = opts.sessionId;
  if (account.authToken) h['Authorization'] = 'Bearer ' + account.authToken;
  if (account.sessionCookie) h['Cookie'] = account.sessionCookie;
  if (!account.authToken && !account.sessionCookie) {
    // tetap kirim penanda bridge; akun tanpa kredensial seharusnya sudah ditolak saat ditambah
    h['x-mmuse-bridge'] = 'chatnus';
  }
  return h;
}

function createRouter(options = {}) {
  const poolMod = options.pool || pool;
  const fetchImpl = options.fetch || ((...a) => fetch(...a));
  const logFn = options.log || mlog;

  function resolveBase(explicit) {
    return String(explicit || (options.baseUrl || '') || poolMod.effectiveBaseUrl() || DEFAULT_BASE).replace(/\/+$/, '');
  }

  function poolError(sel, last = {}) {
    const lastDetail = last.detail ? ': ' + String(last.detail).slice(0, 260) : '';
    // Bila kegagalan terakhir bukan limit (mis. 5xx) dan hanya tersisa akun yang sudah dicoba,
    // laporkan sebagai all_failed, bukan all_cooldown.
    if (sel.error === 'all_cooldown' && last.status && last.status !== 429 && !last.cooldownAll) {
      return new MusePoolError('all_failed',
        'Semua akun Muse AI gagal untuk permintaan ini' + lastDetail, 502,
        { details: last.detail || undefined });
    }
    if (sel.error === 'all_cooldown') {
      return new MusePoolError('all_cooldown',
        'Semua akun Muse AI sedang cooldown. Coba lagi dalam ' + sel.retryAfterSec + ' detik (sampai ' +
        new Date(sel.until).toISOString() + ').', 429,
        { retryAfterSec: sel.retryAfterSec, until: sel.until });
    }
    if (sel.error === 'no_accounts') {
      return new MusePoolError('no_accounts',
        'Belum ada akun Muse AI di pool. Tambahkan akun lewat POST /api/muse/pool atau menu Plugin → Muse AI Pool.', 503);
    }
    if (sel.error === 'all_disabled') {
      return new MusePoolError('all_disabled', 'Semua akun Muse AI dinonaktifkan. Aktifkan lewat menu Plugin → Muse AI Pool.', 503);
    }
    // all_failed: akun aktif ada tetapi semuanya sudah dicoba & gagal di permintaan ini
    const v = poolMod.view();
    if (last.status === 429 || last.cooldownAll) {
      const cooling = v.accounts.filter(a => a.status === 'cooldown');
      const until = cooling.length ? Math.min(...cooling.map(a => a.cooldownUntil || 0)) : 0;
      const retryAfterSec = until ? Math.max(1, Math.ceil((until - Date.now()) / 1000)) : (v.defaultCooldownSec || 60);
      return new MusePoolError('all_cooldown',
        'Semua akun Muse AI terkena limit/cooldown. Coba lagi dalam ' + retryAfterSec + ' detik.' + lastDetail, 429,
        { retryAfterSec, until: until || Date.now() + retryAfterSec * 1000 });
    }
    return new MusePoolError('all_failed',
      'Semua akun Muse AI gagal untuk permintaan ini' + lastDetail, 502,
      { details: last.detail || undefined });
  }

  /**
   * Kirim chat completion lewat pool.
   * @param {object} body  body OpenAI-compatible (messages, stream, ...)
   * @param {object} opts  { headers, sessionId, model, stream, baseUrl, signal, timeoutMs }
   * @returns {Promise<Response>}
   */
  async function chat(body, opts = {}) {
    poolMod.load();
    const cfgView = poolMod.view();
    if (!poolMod.accountCount()) {
      throw poolError({ error: 'no_accounts' });
    }
    if (!poolMod.hasUsableAccounts()) {
      throw poolError({ error: 'all_disabled' });
    }
    const sessionId = (opts.sessionId && String(opts.sessionId).trim()) || deriveSessionId(body, opts.headers) || ('mmuse-' + crypto.randomBytes(8).toString('hex'));
    const strategy = cfgView.strategy;
    const base = resolveBase(opts.baseUrl);
    const url = upstreamUrl(base);
    const stream = opts.stream !== undefined ? !!opts.stream : !!(body && body.stream);
    const model = (opts.model && opts.model !== '*') ? opts.model
      : (body && body.model && body.model !== '*' ? body.model : cfgView.defaultModel);
    const promptEst = estimateTokens(body && body.messages) + estimateTokens(body && body.tools);
    const tried = [];
    let last = { status: 0, detail: '' };
    let attempt = 0;
    const maxAttempts = Math.max(1, cfgView.total);

    while (tried.length < maxAttempts && attempt < maxAttempts + 1) {
      attempt++;
      const sel = poolMod.pick(sessionId, tried);
      if (sel.error) {
        // Jika masih ada akun aktif yang belum dicoba tetapi pick error all_failed, keluar.
        throw poolError(sel, last);
      }
      const acc = sel.account;
      tried.push(acc.id);
      logFn('info', 'pilih akun ' + acc.id + (acc.label ? ' (' + acc.label + ')' : '') +
        ' • strategy=' + strategy + ' • sesi=' + sessionId.slice(0, 24) + ' • percobaan ' + tried.length + '/' + maxAttempts);

      const upBody = { ...(body || {}), model, stream };
      delete upBody.session_id; // sesi dikirim lewat header x-mmuse-session
      const ctl = new AbortController();
      const ms = Number(opts.timeoutMs || process.env.UPSTREAM_TIMEOUT_MS) || 300000;
      const tm = setTimeout(() => ctl.abort(), ms);
      let onAbort;
      if (opts.signal) {
        if (opts.signal.aborted) ctl.abort();
        else { onAbort = () => ctl.abort(); opts.signal.addEventListener('abort', onAbort, { once: true }); }
      }
      const cleanup = () => { clearTimeout(tm); if (opts.signal && onAbort) { try { opts.signal.removeEventListener('abort', onAbort); } catch { /* ignore */ } } };
      let res;
      try {
        res = await fetchImpl(url, {
          method: 'POST',
          headers: upstreamHeaders(acc, { headers: opts.headers, sessionId, stream }),
          body: JSON.stringify(upBody),
          signal: ctl.signal
        });
      } catch (e) {
        cleanup();
        const msg = e && e.name === 'AbortError' ? 'timeout ' + Math.round(ms / 1000) + ' dtk' : (e && e.message ? e.message : String(e));
        last = { status: 0, detail: msg };
        poolMod.recordFailure(acc.id, { cooldownSec: 0, error: msg });
        logFn('warn', 'akun ' + acc.id + ' gagal jaringan: ' + msg + ' → mencoba akun aktif lain');
        continue;
      }

      if (res.ok) {
        const respHeaders = new Headers();
        respHeaders.set('x-mmuse-session', sessionId);
        respHeaders.set('x-muse-account-id', acc.id);
        respHeaders.set('x-muse-pool-strategy', strategy);
        const ct = headerVal(res.headers, 'content-type') || (stream ? 'text/event-stream' : 'application/json');
        respHeaders.set('content-type', ct);
        // Salin header non-rahasia yang berguna
        for (const k of ['cache-control', 'x-request-id', 'retry-after']) {
          const v = headerVal(res.headers, k);
          if (v) respHeaders.set(k, v);
        }
        if (stream && res.body) {
          const t0 = Date.now();
          const counter = new TokenCounter(promptEst);
          const wrapped = res.body.pipeThrough(new TransformStream({
            transform(chunk, controller) {
              try { counter.feed(chunk); } catch { /* hitung token best-effort */ }
              controller.enqueue(chunk);
            },
            flush() {
              try {
                counter.finish();
                poolMod.recordSuccess(acc.id, { tokens: counter.total(), model, sessionId });
                logFn('ok', 'stream akun ' + acc.id + ' selesai • ~' + counter.total() + ' token • ' + ((Date.now() - t0) / 1000).toFixed(1) + ' dtk');
              } catch (e) { logFn('warn', 'gagal mencatat hasil stream: ' + (e && e.message)); }
            }
          }));
          cleanup();
          return new Response(wrapped, { status: res.status, headers: respHeaders });
        }
        const txt = await res.text();
        cleanup();
        let tokens = 0;
        try {
          const j = JSON.parse(txt);
          tokens = j && j.usage ? (Number(j.usage.total_tokens) || ((Number(j.usage.prompt_tokens) || 0) + (Number(j.usage.completion_tokens) || 0))) : 0;
          if (!tokens) tokens = Math.ceil(promptEst + estimateTokens(j && j.choices && j.choices[0] && j.choices[0].message && j.choices[0].message.content));
        } catch {
          tokens = Math.ceil(promptEst + txt.length / 4);
        }
        poolMod.recordSuccess(acc.id, { tokens, model, sessionId });
        return new Response(txt, { status: res.status, headers: respHeaders });
      }

      // --- Tidak OK: baca error, putuskan cooldown/fallback ---
      let errText = '';
      try { errText = await res.text(); } catch { /* ignore */ }
      cleanup();
      const st = res.status;
      const snippet = errText.replace(/\s+/g, ' ').slice(0, 300);
      last = { status: st, detail: 'HTTP ' + st + ' ' + snippet, cooldownAll: false };

      // 400/404/422 biasanya kesalahan permintaan/model, bukan akun → kembalikan langsung
      if ([400, 404, 413, 422].includes(st) && !isLimitText(snippet)) {
        poolMod.recordFailure(acc.id, { cooldownSec: 0, error: snippet });
        logFn('warn', 'permintaan ditolak upstream (HTTP ' + st + '): ' + snippet);
        throw new MusePoolError('upstream_error', 'Muse AI menolak permintaan (HTTP ' + st + '): ' + snippet, st === 404 ? 404 : 400);
      }

      const retryable = [401, 402, 403, 408, 409, 425, 429].includes(st) || st >= 500 || isLimitText(snippet);
      if (!retryable) {
        poolMod.recordFailure(acc.id, { cooldownSec: 0, error: snippet });
        throw new MusePoolError('upstream_error', 'Muse AI error HTTP ' + st + ': ' + snippet, 502);
      }

      let cooldownSec = 0;
      if (st === 429 || (isLimitText(snippet) && st < 500)) {
        cooldownSec = parseRetryAfter(res, snippet, poolMod.view());
      } else if (st === 401) cooldownSec = Math.max(120, Number(poolMod.view().defaultCooldownSec) || 60) * 2;
      else if (st === 402) cooldownSec = Math.max(300, Number(poolMod.view().defaultCooldownSec) || 60);
      else if (st === 403) cooldownSec = Math.max(120, Number(poolMod.view().defaultCooldownSec) || 60);
      // 5xx / 408 / 425: coba akun aktif lain tanpa cooldown (mungkin gangguan sementara)
      poolMod.recordFailure(acc.id, { status: st, cooldownSec, error: snippet });
      logFn('warn', 'akun ' + acc.id + ' → HTTP ' + st +
        (cooldownSec ? ' • cooldown ' + cooldownSec + ' dtk' : ' • tanpa cooldown') +
        ' → fallback ke akun aktif lain');
    }

    // Semua akun yang bisa dicoba sudah habis
    const v = poolMod.view();
    const cooling = v.accounts.filter(a => a.status === 'cooldown');
    if (last.status === 429 || isLimitText(last.detail)) last.cooldownAll = true;
    if (cooling.length && (last.status === 429 || cooling.length >= v.active + 1)) last.cooldownAll = true;
    if (last.status === 429) {
      const until = cooling.length ? Math.min(...cooling.map(a => a.cooldownUntil || 0)) : 0;
      throw new MusePoolError('all_cooldown',
        'Semua akun Muse AI terkena limit/cooldown setelah ' + tried.length + ' percobaan. Coba lagi dalam ' +
        Math.max(1, Math.ceil(((until || Date.now() + 60000) - Date.now()) / 1000)) + ' detik.' +
        (last.detail ? ' Detail terakhir: ' + last.detail : ''), 429,
        { retryAfterSec: Math.max(1, Math.ceil(((until || Date.now() + 60000) - Date.now()) / 1000)), until: until || Date.now() + 60000 });
    }
    throw new MusePoolError('all_failed',
      'Semua akun Muse AI gagal (' + tried.length + ' akun dicoba).' + (last.detail ? ' Detail terakhir: ' + last.detail : ''), 502,
      { details: last.detail || undefined });
  }

  function init() {
    const v = poolMod.view();
    logFn('info', 'multi-account-museai.js aktif • ' + v.total + ' akun (' + v.active + ' aktif, ' + v.cooling +
      ' cooldown, ' + v.disabled + ' nonaktif) • strategy=' + v.strategy + ' • base=' + v.baseUrl);
    return v;
  }

  return { chat, init, resolveBase, deriveSessionId, pool: poolMod };
}

/** Penghitung token streaming SSE (best-effort). */
class TokenCounter {
  constructor(promptEst) {
    this.promptEst = promptEst || 0;
    this.decoder = new TextDecoder();
    this.buf = '';
    this.chars = 0;
    this.usageTokens = 0;
    this.done = false;
  }
  feed(chunk) {
    try { this.buf += this.decoder.decode(chunk, { stream: true }); } catch { return; }
    const lines = this.buf.split('\n');
    this.buf = lines.pop() || '';
    for (const line of lines) this._line(line);
  }
  _line(line) {
    if (!line.startsWith('data:')) return;
    const data = line.slice(5).trim();
    if (!data || data === '[DONE]') return;
    try {
      const d = JSON.parse(data);
      if (d.usage && (d.usage.total_tokens || d.usage.completion_tokens)) {
        this.usageTokens = Number(d.usage.total_tokens) || (Number(d.usage.prompt_tokens) || this.promptEst) + (Number(d.usage.completion_tokens) || 0);
      }
      const delta = d.choices && d.choices[0] && d.choices[0].delta && d.choices[0].delta.content;
      if (typeof delta === 'string') this.chars += delta.length;
    } catch { /* potongan JSON belum lengkap */ }
  }
  finish() {
    if (this.done) return;
    this.done = true;
    try { this.buf += this.decoder.decode(); } catch { /* ignore */ }
    if (this.buf) this._line(this.buf);
  }
  total() {
    if (this.usageTokens) return Math.max(0, Math.round(this.usageTokens));
    return Math.ceil(this.promptEst + this.chars / 4);
  }
}

// ---------------------------------------------------------------------------
// Mode mandiri: `node multi-account-museai.js` → bridge lokal (opsional)
// Saat `npm start`, server.ts memanggil createRouter().init() dan endpoint
// /api/muse/pool sudah tersedia di server utama. Mode ini untuk bridge terpisah.
// ---------------------------------------------------------------------------
function startStandalone() {
  const router = createRouter();
  const port = Number(process.env.MUSE_POOL_PORT || process.env.MUSE_BRIDGE_PORT) || 8790;
  const host = process.env.MUSE_POOL_HOST || '127.0.0.1';
  const token = process.env.MUSE_POOL_TOKEN || '';
  const cors = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization, x-mmuse-session',
    'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS'
  };
  const sendJson = (res, code, obj) => {
    if (res.headersSent) return;
    res.writeHead(code, { ...cors, 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify(obj));
  };
  const readBody = (req) => new Promise((resolve) => {
    let b = '';
    req.on('data', (c) => { b += c; if (b.length > 30e6) req.destroy(); });
    req.on('end', () => { try { resolve(JSON.parse(b || '{}')); } catch { resolve({}); } });
    req.on('error', () => resolve({}));
  });
  const authed = (req) => !token || headerVal(req.headers, 'authorization').replace(/^Bearer\s+/i, '') === token;

  const srv = http.createServer(async (req, res) => {
    try {
      if (req.method === 'OPTIONS') { res.writeHead(204, cors); return void res.end(); }
      const u = new URL(req.url || '/', 'http://x');
      const url = u.pathname;
      if (url === '/health') return sendJson(res, 200, { ok: true, service: 'muse-pool-bridge', ...pool.view() });
      if (url === '/v1/chat/completions' && req.method === 'POST') {
        if (!authed(req)) return sendJson(res, 401, { error: { message: 'Token bridge salah' } });
        const body = await readBody(req);
        const r = await router.chat(body, { headers: req.headers, stream: !!body.stream });
        res.writeHead(r.status, {
          ...cors,
          'Content-Type': r.headers.get('content-type') || 'application/json',
          'x-mmuse-session': r.headers.get('x-mmuse-session') || '',
          'x-muse-account-id': r.headers.get('x-muse-account-id') || ''
        });
        if (!r.body) return void res.end();
        for await (const ch of r.body) res.write(ch);
        return void res.end();
      }
      if (url === '/api/muse/pool' || url.startsWith('/api/muse/pool/')) {
        if (!authed(req)) return sendJson(res, 401, { error: 'Token salah atau kosong' });
        const m = req.method || 'GET';
        const body = ['POST', 'PUT', 'DELETE'].includes(m) ? await readBody(req) : {};
        if (url === '/api/muse/pool' && m === 'GET') return sendJson(res, 200, { ok: true, ...pool.view() });
        if (url === '/api/muse/pool' && (m === 'POST' || m === 'PUT')) {
          if (body.action === 'config' || body.strategy !== undefined || body.baseUrl !== undefined || body.defaultModel !== undefined) {
            const c = pool.setConfig(body.config || body);
            if (c.error) return sendJson(res, 400, { error: c.error });
          }
          if (body.action === 'reset-all') { pool.resetAll({ resetUsage: !!body.resetUsage }); return sendJson(res, 200, { ok: true, ...pool.view() }); }
          if (body.action === 'import') { const r = pool.shareImport(body.payload || body.share || body.data, { replace: !!body.replace }); return sendJson(res, r.error ? 400 : 200, r.error ? { error: r.error } : { ok: true, ...pool.view(), result: { added: r.added, updated: r.updated, skipped: r.skipped } }); }
          if (body.action === 'export') return sendJson(res, 200, { ok: true, share: pool.shareExport(body.includeSecrets !== false) });
          const acc = body.account || body;
          if (acc && (acc.sessionCookie !== undefined || acc.session_cookie !== undefined || acc.cookie !== undefined || acc.authToken !== undefined || acc.auth_token !== undefined || acc.authtoken !== undefined || acc.token !== undefined)) {
            if (body.action === 'update' || (acc.id && pool.findAccount(acc.id) && body.action !== 'add')) {
              const r = pool.updateAccount(acc.id, acc);
              return sendJson(res, r.error ? 404 : 200, r.error ? { error: r.error } : { ok: true, account: r.account, ...pool.view() });
            }
            const r = pool.addAccount(acc);
            return sendJson(res, r.error ? 400 : 200, r.error ? { error: r.error } : { ok: true, account: r.account, ...pool.view() });
          }
          return sendJson(res, 200, { ok: true, ...pool.view() });
        }
        // Rute berbasis path agar setara dengan server utama (/api/muse/pool/*)
        if (url === '/api/muse/pool/reset-all' && (m === 'POST' || m === 'PUT')) {
          pool.resetAll({ resetUsage: !!body.resetUsage });
          return sendJson(res, 200, { ok: true, ...pool.view() });
        }
        if (url === '/api/muse/pool/export' && (m === 'POST' || m === 'GET')) {
          return sendJson(res, 200, { ok: true, share: pool.shareExport(body.includeSecrets !== false) });
        }
        if (url === '/api/muse/pool/import' && m === 'POST') {
          const r = pool.shareImport(body.payload ?? body.share ?? body.data ?? body, { replace: !!body.replace });
          return sendJson(res, r.error ? 400 : 200, r.error ? { error: r.error } : { ok: true, ...pool.view(), result: { added: r.added, updated: r.updated, skipped: r.skipped } });
        }
        let mm = /^\/api\/muse\/pool\/([^/]+)\/reset$/.exec(url);
        if (mm && (m === 'POST' || m === 'PUT')) {
          const r = pool.resetAccount(decodeURIComponent(mm[1]), { resetUsage: !!body.resetUsage });
          return sendJson(res, r.error ? 404 : 200, r.error ? { error: r.error } : { ok: true, account: r.account, ...pool.view() });
        }
        mm = /^\/api\/muse\/pool\/([^/]+)\/toggle$/.exec(url);
        if (mm && (m === 'POST' || m === 'PUT')) {
          const id = decodeURIComponent(mm[1]);
          const a = pool.findAccount(id);
          if (!a) return sendJson(res, 404, { error: 'Akun tidak ditemukan' });
          const r = pool.updateAccount(id, { status: body.enabled === false || a.status !== 'disabled' ? 'disabled' : 'active' });
          return sendJson(res, r.error ? 400 : 200, r.error ? { error: r.error } : { ok: true, account: r.account, ...pool.view() });
        }
        mm = /^\/api\/muse\/pool\/([^/]+)$/.exec(url);
        if (mm && (m === 'DELETE' || (m === 'PUT' && body.status !== undefined))) {
          const id = decodeURIComponent(mm[1]);
          if (m === 'DELETE') {
            const r = pool.removeAccount(id);
            return sendJson(res, r.error ? 404 : 200, r.error ? { error: r.error } : { ok: true, removed: r.id });
          }
          const r = pool.updateAccount(id, body);
          return sendJson(res, r.error ? 404 : 200, r.error ? { error: r.error } : { ok: true, account: r.account, ...pool.view() });
        }
        return sendJson(res, 404, { error: 'Endpoint tidak ada' });
      }
      sendJson(res, 404, { error: 'Endpoint tidak ada' });
    } catch (e) {
      const code = e && e.name === 'MusePoolError' ? e.status : 500;
      const obj = { error: { message: e && e.message ? e.message : String(e), code: e && e.code ? e.code : 'internal' } };
      if (e && e.retryAfterSec) { obj.error.retryAfterSec = e.retryAfterSec; obj.error.until = e.until; }
      sendJson(res, code, obj);
    }
  });
  srv.listen(port, host, () => {
    console.log('[muse-pool] bridge mandiri aktif di http://' + host + ':' + port + ' (POST /v1/chat/completions, /api/muse/pool)');
    router.init();
  });
  return srv;
}

module.exports = {
  MusePoolError,
  TokenCounter,
  deriveSessionId,
  createRouter,
  pool,
  startStandalone
};

if (require.main === module) startStandalone();
