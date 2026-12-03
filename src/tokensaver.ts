import { open } from './store';
import { stripAnsi } from './util';

export interface SaverCfg { rtk?: boolean; caveman?: '' | 'lite' | 'full' | 'ultra'; ponytail?: boolean; max?: number }
export const stats = open('tokensaver.json', { req: 0, saved: 0, orig: 0 });

/** RTK: bersihkan output tool (ANSI, spasi, baris berulang) dan pangkas yang terlalu panjang. */
export function clean(t: string, max?: number): string {
  let o = stripAnsi(t).replace(/\r\n/g, '\n').replace(/[ \t]+$/gm, '').replace(/\n{3,}/g, '\n\n');
  const R: string[] = []; let p: string | null = null, c = 0;
  const fl = () => { if (p !== null) R.push(c > 2 ? p + '  [x' + c + ']' : Array(c).fill(p).join('\n')); };
  for (const l of o.split('\n')) { if (l === p && l.trim()) c++; else { fl(); p = l; c = 1; } }
  fl(); o = R.join('\n');
  if (max && o.length > max) { const h = Math.floor(max * 0.65); o = o.slice(0, h) + '\n... [' + (o.length - max) + ' karakter dipangkas] ...\n' + o.slice(o.length - (max - h)); }
  return o;
}
const text = (t: string, max?: number): string => { try { const o = clean(t, max); return o.length < t.length ? o : t; } catch { return t; } };

const CM: Record<string, string> = {
  lite: 'Gaya jawaban: ringkas dan langsung. Tanpa basa-basi, tanpa mengulang pertanyaan, tanpa kalimat penutup. Pakai bahasa yang sama dengan pengguna. Kode, perintah, dan istilah teknis harus tetap utuh dan akurat.',
  full: 'Gaya jawaban caveman: kalimat pendek dan padat, buang kata sambung, sapaan, dan penjelasan berlebih. Contoh: "Bug di loop. Index mulai 1, harusnya 0. Perbaiki:" lalu kode. Pakai bahasa yang sama dengan pengguna. Kode, perintah, path, dan istilah teknis tetap persis dan lengkap.',
  ultra: 'Gaya jawaban ultra singkat: bentuk telegram, singkatan umum, simbol (→, =, ≠). Hanya inti. Kode dan perintah tetap lengkap dan benar, jangan dipotong. Bahasa sama dengan pengguna. Jika pengguna meminta penjelasan panjang, ikuti permintaannya.'
};
const PT = 'Tulis kode seminimal mungkin (YAGNI): hanya yang diminta, tanpa abstraksi, fitur, atau penanganan error spekulatif. Utamakan menghapus atau menyederhanakan daripada menambah. Jelaskan seperlunya.';

type Msg = { role?: string; content?: any; [k: string]: any };
export function apply(msgs: Msg[] | undefined, cfg: SaverCfg): { messages: Msg[]; saved: number; orig: number } {
  let saved = 0, orig = 0;
  const tx = (s: any) => { if (typeof s !== 'string') return s; orig += s.length; const n = text(s, cfg.max); saved += s.length - n.length; return n; };
  const part = (x: any) => (x && x.type === 'text' ? { ...x, text: tx(x.text) } : x);
  const fix = (c: any) => (typeof c === 'string' ? tx(c) : Array.isArray(c) ? c.map(part) : c);
  const out = (msgs || []).map(m => {
    if (!cfg.rtk || !m) return m;
    if (m.role === 'tool') return { ...m, content: fix(m.content) };
    if (Array.isArray(m.content) && m.content.some((x: any) => x && x.type === 'tool_result'))
      return { ...m, content: m.content.map((x: any) => (x && x.type === 'tool_result' ? { ...x, content: fix(x.content) } : x)) };
    return m;
  });
  const add: string[] = [];
  if (cfg.caveman && CM[cfg.caveman]) add.push(CM[cfg.caveman]);
  if (cfg.ponytail) add.push(PT);
  if (add.length) {
    const sys = add.join('\n\n'), i = out.findIndex(m => m && m.role === 'system');
    if (i >= 0 && typeof out[i].content === 'string') out[i] = { ...out[i], content: out[i].content + '\n\n' + sys };
    else out.unshift({ role: 'system', content: sys });
  }
  return { messages: out, saved, orig };
}
export function record(saved: number, orig: number): void { stats.data.req++; stats.data.saved += saved; stats.data.orig += orig; stats.save(); }
