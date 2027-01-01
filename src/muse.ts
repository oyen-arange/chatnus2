/**
 * Jembatan TypeScript ke `multi-account-museai.js` + `muse-pool.js` (CommonJS di root proyek).
 * Dipakai oleh server.ts (endpoint /api/muse/pool) dan gateway.ts (routing combo).
 */
import path from 'node:path';
import { PROJECT_DIR } from './config';

// Modul root sengaja CommonJS agar bisa dijalankan langsung dengan `node multi-account-museai.js`.
// eslint-disable-next-line @typescript-eslint/no-var-requires
const mod = require(path.join(PROJECT_DIR, 'multi-account-museai.js'));
const router: any = mod.createRouter({});
export const musePool: any = router.pool;

export function initMuse(): void {
  try { router.init(); } catch (e) { console.warn('[muse-pool] init gagal: ' + (e instanceof Error ? e.message : String(e))); }
}

export function museHasUsableAccounts(): boolean {
  try { return !!musePool.hasUsableAccounts() && musePool.accountCount() > 0; } catch { return false; }
}
export function museAccountCount(): number {
  try { return Number(musePool.accountCount()) || 0; } catch { return 0; }
}
export function museDefaultModel(): string {
  try { const v = musePool.view(); return String(v.defaultModel || process.env.MUSE_POOL_MODEL || 'muse-spark-1.3'); } catch { return process.env.MUSE_POOL_MODEL || 'muse-spark-1.3'; }
}

export interface MuseChatOpts {
  model?: string;
  stream?: boolean;
  sessionId?: string;
  headers?: Record<string, string | string[] | undefined>;
  signal?: AbortSignal;
  timeoutMs?: number;
  baseUrl?: string;
}
export function museChat(body: any, opts: MuseChatOpts = {}): Promise<Response> {
  return router.chat(body, opts);
}

/** Ringkas error pool untuk dipakai gateway / endpoint. */
export function museErrorInfo(e: any): { code: string; message: string; status: number; retryAfterSec: number; until: number } {
  return {
    code: String((e && e.code) || 'muse_error'),
    message: e instanceof Error ? e.message : String(e),
    status: Number((e && e.status) || 502) || 502,
    retryAfterSec: Number((e && e.retryAfterSec) || 0) || 0,
    until: Number((e && e.until) || 0) || 0
  };
}

export interface ApiResult { status: number; body: Record<string, unknown> }

const ok = (body: Record<string, unknown>): ApiResult => ({ status: 200, body: { ok: true, ...body } });
const bad = (error: string, status = 400): ApiResult => ({ status, body: { error } });

/** Penanganan endpoint /api/muse/pool* (dipanggil dari server.ts). */
export function museApi(method: string, rest: string, d: any = {}): ApiResult {
  const m = method.toUpperCase();
  const body = d && typeof d === 'object' ? d : {};
  try {
    if (!rest) {
      if (m === 'GET') return ok(musePool.view());
      if (m === 'POST' || m === 'PUT') {
        const action = String(body.action || '').toLowerCase();
        const acc = body.account && typeof body.account === 'object' ? body.account : null;
        let did = false;
        const confKeys = ['strategy', 'baseUrl', 'defaultModel', 'defaultCooldownSec'];
        const hasConf = confKeys.some(k => body[k] !== undefined) || (body.config && typeof body.config === 'object');
        if (action === 'config' || (hasConf && !acc)) {
          const r = musePool.setConfig(body.config && typeof body.config === 'object' ? { ...body.config, ...pickConf(body) } : body);
          if (r && r.error) return bad(r.error);
          did = true;
        } else if (hasConf && acc) {
          const r = musePool.setConfig(pickConf(body));
          if (r && r.error) return bad(r.error);
          did = true;
        }
        if (action === 'reset-all' || action === 'resetall' || action === 'reset_all') {
          const r = musePool.resetAll({ resetUsage: !!body.resetUsage });
          return ok({ ...musePool.view(), result: r });
        }
        if (action === 'export' || action === 'share-export') {
          return ok({ share: musePool.shareExport(body.includeSecrets !== false) });
        }
        if (action === 'import' || action === 'share-import') {
          const r = musePool.shareImport(body.payload ?? body.share ?? body.data ?? body.accounts ?? body, { replace: !!body.replace });
          if (r && r.error) return bad(String(r.error));
          return ok({ ...musePool.view(), result: { added: r.added, updated: r.updated, skipped: r.skipped } });
        }
        const target = acc || body;
        const hasCred = ['sessionCookie', 'session_cookie', 'cookie', 'authToken', 'auth_token', 'authtoken', 'token'].some(k => target[k] !== undefined);
        if (action === 'add' || action === 'create' || (hasCred && action !== 'update')) {
          const id = target.id ? String(target.id) : '';
          if (id && musePool.findAccount(id) && action !== 'add') {
            const r = musePool.updateAccount(id, target);
            if (r && r.error) return bad(String(r.error), 404);
            return ok({ account: r.account, ...musePool.view() });
          }
          const r = musePool.addAccount(target);
          if (r && r.error) return bad(String(r.error), 400);
          return ok({ account: r.account, ...musePool.view() });
        }
        if (action === 'update' || action === 'edit') {
          const id = String(target.id || body.id || '');
          if (!id) return bad('id akun wajib diisi');
          const r = musePool.updateAccount(id, target);
          if (r && r.error) return bad(String(r.error), 404);
          return ok({ account: r.account, ...musePool.view() });
        }
        // tanpa action khusus: anggap konfigurasi / view
        return ok({ ...musePool.view(), changed: did });
      }
      return bad('Method tidak didukung', 405);
    }
    // rest: "<id>" atau "<id>/reset" atau "export"/"import"
    if (rest === 'export' && (m === 'POST' || m === 'GET')) return ok({ share: musePool.shareExport(body.includeSecrets !== false) });
    if (rest === 'import' && m === 'POST') {
      const r = musePool.shareImport(body.payload ?? body.share ?? body.data ?? body, { replace: !!body.replace });
      if (r && r.error) return bad(String(r.error));
      return ok({ ...musePool.view(), result: { added: r.added, updated: r.updated, skipped: r.skipped } });
    }
    if (rest === 'reset-all' && m === 'POST') {
      const r = musePool.resetAll({ resetUsage: !!body.resetUsage });
      return ok({ ...musePool.view(), result: r });
    }
    const parts = rest.split('/').filter(Boolean).map(p => { try { return decodeURIComponent(p); } catch { return p; } });
    const id = parts[0] || '';
    const action = (parts[1] || '').toLowerCase();
    if (!id) return bad('id akun wajib diisi');
    if (!action) {
      if (m === 'DELETE') {
        const r = musePool.removeAccount(id);
        if (r && r.error) return bad(String(r.error), 404);
        return ok({ removed: r.id, ...musePool.view() });
      }
      if (m === 'PUT' || m === 'PATCH' || m === 'POST') {
        const r = musePool.updateAccount(id, body);
        if (r && r.error) return bad(String(r.error), 404);
        return ok({ account: r.account, ...musePool.view() });
      }
      if (m === 'GET') {
        const a = musePool.findAccount(id);
        if (!a) return bad('Akun tidak ditemukan', 404);
        return ok({ account: musePool.publicAccount(a) });
      }
      return bad('Method tidak didukung', 405);
    }
    if (action === 'reset' && (m === 'POST' || m === 'PUT')) {
      const r = musePool.resetAccount(id, { resetUsage: !!body.resetUsage });
      if (r && r.error) return bad(String(r.error), 404);
      return ok({ account: r.account, ...musePool.view() });
    }
    if (action === 'toggle' && (m === 'POST' || m === 'PUT')) {
      const a = musePool.findAccount(id);
      if (!a) return bad('Akun tidak ditemukan', 404);
      const r = musePool.updateAccount(id, { status: body.enabled === false || a.status !== 'disabled' ? 'disabled' : 'active' });
      if (r && r.error) return bad(String(r.error), 400);
      return ok({ account: r.account, ...musePool.view() });
    }
    return bad('Aksi tidak dikenal: ' + action, 404);
  } catch (e) {
    return bad(e instanceof Error ? e.message : String(e), 500);
  }
}

function pickConf(o: any): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const k of ['strategy', 'baseUrl', 'defaultModel', 'defaultCooldownSec']) if (o && o[k] !== undefined) out[k] = o[k];
  return out;
}
