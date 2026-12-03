import fs from 'node:fs';
import path from 'node:path';
import { DATA_DIR, BOOT } from './config';
import { stripAnsi } from './util';

export type Level = 'I' | 'W' | 'E' | 'OK';
export interface LogRow { id: number; t: number; lv: Level; tag: string; msg: string }

const FILE = path.join(DATA_DIR, 'logs.ndjson');
const rows: LogRow[] = [];
const subs = new Set<(r: LogRow) => void>();
let seq = 0;

// Riwayat: muat 800 baris terakhir dari sesi sebelumnya
try {
  const tail = fs.readFileSync(FILE, 'utf8').split('\n').filter(Boolean).slice(-800);
  for (const l of tail) { try { const r = JSON.parse(l) as LogRow; rows.push(r); seq = Math.max(seq, r.id); } catch { /* baris rusak */ } }
} catch { /* belum ada */ }

export function clog(lv: Level, tag: string, msg: unknown): void {
  for (const line of stripAnsi(String(msg)).split(/\r?\n|\r/)) {
    if (!line.trim()) continue;
    const r: LogRow = { id: ++seq, t: Date.now(), lv, tag, msg: line.slice(0, 2000) };
    rows.push(r);
    subs.forEach(f => { try { f(r); } catch { /* pelanggan putus */ } });
    fs.appendFile(FILE, JSON.stringify(r) + '\n', () => { /* best effort */ });
  }
  while (rows.length > 3000) rows.shift();
  try { if (fs.statSync(FILE).size > 4e6) fs.renameSync(FILE, FILE + '.1'); } catch { /* ok */ }
}

export function hookConsole(): void {
  const l = console.log.bind(console), w = console.warn.bind(console), e = console.error.bind(console);
  console.log = (...a: unknown[]) => { l(...a); clog('I', 'server', a.join(' ')); };
  console.warn = (...a: unknown[]) => { w(...a); clog('W', 'server', a.join(' ')); };
  console.error = (...a: unknown[]) => { e(...a); clog('E', 'server', a.join(' ')); };
}
export const since = (n: number, max = 600): LogRow[] => rows.filter(r => r.id > n).slice(-max);
export const lastId = (): number => seq;
export const clear = (): void => { rows.length = 0; try { fs.writeFileSync(FILE, ''); } catch { /* ok */ } };
export const subscribe = (f: (r: LogRow) => void): (() => void) => { subs.add(f); return () => subs.delete(f); };
export const bootTime = BOOT;
export const lvOf = (l: string, d: Level): Level =>
  /\b(error|err!|fatal|failed|gagal|traceback|exception|not found|tidak ditemukan)\b/i.test(l) ? 'E' : d;
