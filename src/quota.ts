import { open } from './store';
import { today } from './util';

interface Bucket { n: number; pt: number; ct: number; err: number }
interface Prov {
  d: string; n: number; // kompatibel dengan antarmuka lama: tanggal & jumlah request hari ini
  day: Bucket; total: Bucket; models: Record<string, Bucket>; keys: Record<string, Bucket>;
  cool: Record<string, number>; last429?: number;
}
export interface Limit { reqPerDay?: number; tokPerDay?: number; resetHourUTC?: number }
const B = (): Bucket => ({ n: 0, pt: 0, ct: 0, err: 0 });
const db = open('usage.json', { providers: {} as Record<string, Prov>, limits: {} as Record<string, Limit> });

function prov(p: string): Prov {
  const d = today(), u = (db.data.providers[p] = db.data.providers[p] || { d, n: 0, day: B(), total: B(), models: {}, keys: {}, cool: {} });
  if (u.d !== d) { u.d = d; u.n = 0; u.day = B(); }
  return u;
}
const add = (b: Bucket, pt: number, ct: number, ok: boolean) => { b.n++; b.pt += pt; b.ct += ct; if (!ok) b.err++; };

export function record(p: string, model: string, keyId: string, pt: number, ct: number, ok = true): void {
  const u = prov(p);
  if (ok) u.n++;
  add(u.day, pt, ct, ok); add(u.total, pt, ct, ok);
  add((u.models[model] = u.models[model] || B()), pt, ct, ok);
  add((u.keys[keyId] = u.keys[keyId] || B()), pt, ct, ok);
  db.save();
}
/** Tandai key kena limit (429/402): dilewati sampai cooldown habis. */
export function cooldown(p: string, keyId: string, sec: number): void {
  const u = prov(p); u.cool[keyId] = Date.now() + Math.max(5, sec) * 1000; u.last429 = Date.now(); db.save();
}
export function clearCool(p: string, keyId: string): void { const u = prov(p); if (u.cool[keyId]) { delete u.cool[keyId]; db.save(); } }
export const isCool = (p: string, keyId: string): boolean => (prov(p).cool[keyId] || 0) > Date.now();
export function overLimit(p: string): boolean {
  const l = db.data.limits[p], u = prov(p);
  return !!l && ((!!l.reqPerDay && u.day.n >= l.reqPerDay) || (!!l.tokPerDay && u.day.pt + u.day.ct >= l.tokPerDay));
}
export const setLimit = (p: string, l: Limit): void => { db.data.limits[p] = l; db.save(); };

function nextReset(h = 0): number {
  const n = new Date(); const t = Date.UTC(n.getUTCFullYear(), n.getUTCMonth(), n.getUTCDate(), h);
  return t > Date.now() ? t : t + 864e5;
}
/** Bentuk lama: {provider: {d, n}} dipakai halaman Quota Tracker; field tambahan aman diabaikan klien lama. */
export function legacy(): Record<string, unknown> {
  const o: Record<string, unknown> = {};
  for (const p of Object.keys(db.data.providers)) { const u = prov(p); o[p] = { d: u.d, n: u.n, pt: u.day.pt, ct: u.day.ct, err: u.day.err, cool: Object.values(u.cool).filter(t => t > Date.now()).length }; }
  return o;
}
export function snapshot() {
  const out: Record<string, unknown> = {};
  const names = new Set([...Object.keys(db.data.providers), ...Object.keys(db.data.limits)]);
  for (const p of names) {
    const u = prov(p), l = db.data.limits[p] || {};
    out[p] = {
      today: u.day, total: u.total, models: u.models, keys: u.keys, limit: l,
      remainingReq: l.reqPerDay ? Math.max(0, l.reqPerDay - u.day.n) : null,
      remainingTok: l.tokPerDay ? Math.max(0, l.tokPerDay - u.day.pt - u.day.ct) : null,
      resetAt: new Date(nextReset(l.resetHourUTC || 0)).toISOString(),
      coolingKeys: Object.entries(u.cool).filter(([, t]) => t > Date.now()).map(([k, t]) => ({ key: k, until: new Date(t).toISOString() }))
    };
  }
  return out;
}
export const reset = (p?: string): void => { if (p) delete db.data.providers[p]; else db.data.providers = {}; db.save(); };
