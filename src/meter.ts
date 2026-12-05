import crypto from 'node:crypto';

/** Pemantau token realtime: dipakai jalur Node dan sidecar Go; satu aliran SSE untuk antarmuka. */
export interface Live { id: string; model: string; provider: string; state: 'run' | 'done' | 'err'; pt: number; ct: number; tps: number; t0: number; src: 'node' | 'go' }
const live = new Map<string, Live>();
const subs = new Set<(e: Live) => void>();
const done = new Set<string>();
export const totals = { req: 0, pt: 0, ct: 0, since: Date.now() };
const lastTick = new Map<string, number>();

const isCJK = (c: number): boolean => (c >= 0x4e00 && c <= 0x9fff) || (c >= 0x3040 && c <= 0x30ff) || (c >= 0xac00 && c <= 0xd7af);
/** Perkiraan token bertahap (logika sama dengan sidecar Go): kata ≈ 1 token/4 huruf, tanda baca & CJK ≈ 1/karakter. */
export class TokCounter {
  n = 0; run = 0;
  private flush(): void { if (this.run > 0) { this.n += Math.ceil(this.run / 4); this.run = 0; } }
  add(s: string): void {
    for (const ch of s) {
      const c = ch.codePointAt(0) as number;
      if (isCJK(c)) { this.flush(); this.n++; }
      else if (/[\p{L}\p{N}]/u.test(ch)) this.run++;
      else if (/\s/.test(ch)) this.flush();
      else { this.flush(); this.n++; }
    }
  }
  total(): number { return this.n + Math.ceil(this.run / 4); }
}
export const estTokens = (s: string): number => { const t = new TokCounter(); t.add(s); return t.total(); };
export const newId = (): string => crypto.randomBytes(6).toString('hex');

const emit = (l: Live): void => { subs.forEach(f => { try { f(l); } catch { /* pelanggan putus */ } }); };
function finishTotals(l: Live): void {
  if (done.has(l.id)) return;
  done.add(l.id); totals.req++; totals.pt += l.pt; totals.ct += l.ct;
  setTimeout(() => { live.delete(l.id); done.delete(l.id); lastTick.delete(l.id); }, 10000).unref?.();
}
export function begin(x: { id: string; model: string; provider: string; pt: number }, src: 'node' | 'go' = 'node'): void {
  const l: Live = { ...x, state: 'run', ct: 0, tps: 0, t0: Date.now(), src };
  live.set(l.id, l); emit(l);
}
export function tick(id: string, ct: number): void {
  const l = live.get(id), now = Date.now();
  if (!l || now - (lastTick.get(id) || 0) < 250) return;
  lastTick.set(id, now); l.ct = ct; l.tps = ct / Math.max(0.001, (now - l.t0) / 1000); emit(l);
}
export function end(id: string, pt: number, ct: number, ok = true): void {
  const l = live.get(id); if (!l) return;
  l.pt = pt; l.ct = ct; l.state = ok ? 'done' : 'err'; l.tps = ct / Math.max(0.001, (Date.now() - l.t0) / 1000);
  finishTotals(l); emit(l);
}
/** Peristiwa dari sidecar Go. */
export function merge(events: Live[]): void {
  for (const e of events) {
    if (!e || typeof e.id !== 'string') continue;
    const l: Live = { id: e.id, model: String(e.model || ''), provider: String(e.provider || ''), state: e.state === 'done' || e.state === 'err' ? e.state : 'run',
      pt: +e.pt || 0, ct: +e.ct || 0, tps: +e.tps || 0, t0: +e.t0 || Date.now(), src: 'go' };
    live.set(l.id, l);
    if (l.state !== 'run') finishTotals(l);
    emit(l);
  }
}
export const snapshot = () => ({ live: [...live.values()], totals });
export const subscribe = (f: (e: Live) => void): (() => void) => { subs.add(f); return () => subs.delete(f); };
