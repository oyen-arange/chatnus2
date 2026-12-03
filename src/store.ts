import fs from 'node:fs';
import path from 'node:path';
import { DATA_DIR } from './config';

/** File JSON persisten: tulis atomik (tmp + rename), izin 0600, ditunda 300 ms agar tidak boros I/O. */
export class JsonFile<T extends object> {
  data: T;
  private file: string;
  private timer: NodeJS.Timeout | null = null;
  constructor(name: string, defaults: T) {
    this.file = path.join(DATA_DIR, name);
    this.data = defaults;
    try { this.data = { ...defaults, ...JSON.parse(fs.readFileSync(this.file, 'utf8')) }; } catch { /* pakai default */ }
  }
  save(): void {
    if (this.timer) return;
    this.timer = setTimeout(() => { this.timer = null; this.flush(); }, 300);
    this.timer.unref?.();
  }
  flush(): void {
    try {
      const tmp = this.file + '.tmp';
      fs.writeFileSync(tmp, JSON.stringify(this.data, null, 2), { mode: 0o600 });
      fs.renameSync(tmp, this.file);
    } catch { /* disk penuh / read-only: abaikan, jangan matikan server */ }
  }
}
const all: JsonFile<any>[] = [];
export const open = <T extends object>(name: string, d: T): JsonFile<T> => { const f = new JsonFile(name, d); all.push(f); return f; };
export const flushAll = (): void => all.forEach(f => f.flush());
