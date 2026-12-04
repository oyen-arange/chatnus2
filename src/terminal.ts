import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawn, ChildProcess } from 'node:child_process';
import { ROOT, JOB_MS, SAFE_MODE, TERMINAL_ON } from './config';
import { clog, lvOf } from './logs';

export interface Job {
  id: string; cmd: string; cwd: string; src: string; so: string; se: string; code: number | null;
  done: boolean; t0: number; t1: number; child?: ChildProcess; kill(): void; write(s: string): boolean;
}
const JOBS = new Map<string, Job>();
const MAX_JOBS = 8;
// Ukuran folder unduhan/clone sementara milik installer (Hermes): bukti nyata bahwa proses masih bergerak.
const dirSize = (d: string, depth = 0): number => {
  let n = 0;
  try {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const f = path.join(d, e.name);
      if (e.isDirectory()) { if (depth < 6) n += dirSize(f, depth + 1); }
      else { try { n += fs.statSync(f).size; } catch { /* hilang */ } }
    }
  } catch { /* tidak ada */ }
  return n;
};
export function peekDownloads(): { name: string; bytes: number }[] {
  const la = process.env.LOCALAPPDATA, roots = [os.tmpdir()];
  if (la) roots.push(path.join(la, 'hermes'), path.join(la, 'hermes', 'tools'));
  const out: { name: string; bytes: number }[] = [];
  for (const r of roots) {
    try {
      for (const e of fs.readdirSync(r, { withFileTypes: true }))
        if (e.isDirectory() && /^(hermes-[a-z]+-bootstrap-|\.hermes-clone-|\.staging-git-bootstrap-)/.test(e.name))
          out.push({ name: e.name.replace(/-\d+(-\d+)?$/, ''), bytes: dirSize(path.join(r, e.name)) });
    } catch { /* folder belum ada */ }
  }
  return out;
}

const cap = (s: string, c: unknown, n = 1e6): string => (s + c).slice(-n);

// Pola bahaya yang jelas. BUKAN sandbox: perlindungan utama tetap token + HOST=127.0.0.1.
const DENY: RegExp[] = [
  /\brm\s+(-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r)[a-z]*\s+(--no-preserve-root\s+)?(\/|~|\$HOME|\*)(\s|$)/i,
  /\bmkfs(\.\w+)?\b/i, /\bdd\s+if=.*\bof=\/dev\//i, />\s*\/dev\/(sd|nvme|mmcblk)/i,
  /:\(\)\s*\{\s*:\|:&\s*\};:/, /\b(shutdown|poweroff|halt)\b(?!\s*-c)/i, /\breboot\b/i,
  /\bformat\s+[a-z]:/i, /\bdel\s+(\/[a-z]\s+)*[a-z]:\\\s*$/i, /\brd\s+\/s\s+\/q\s+[a-z]:\\\s*$/i,
  /\bchmod\s+-R\s+777\s+\/(\s|$)/i
];
export function guard(cmd: string): string | null {
  if (!TERMINAL_ON) return 'Terminal dimatikan (IB_TERMINAL=0)';
  if (SAFE_MODE && DENY.some(r => r.test(cmd))) return 'Diblokir mode aman (IB_SAFE_MODE=1): perintah terlihat merusak sistem';
  return null;
}

const childEnv = (extra?: Record<string, string>): NodeJS.ProcessEnv => {
  const e: NodeJS.ProcessEnv = { ...process.env, ...(extra || {}) };
  delete e.IB_TOKEN; // proses anak tidak boleh membaca token admin
  return e;
};

export function killTree(p: ChildProcess): void {
  try {
    if (process.platform === 'win32' && p.pid) spawn('taskkill', ['/pid', String(p.pid), '/T', '/F'], { windowsHide: true });
    else if (p.pid) process.kill(-p.pid, 'SIGKILL');
  } catch { try { p.kill('SIGKILL'); } catch { /* sudah mati */ } }
}

function spawnShell(cmd: string, cwd: string, env: NodeJS.ProcessEnv, shell?: string): ChildProcess {
  const win = process.platform === 'win32';
  if (win && shell === 'powershell') return spawn('powershell.exe', ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', cmd], { cwd, env, windowsHide: true });
  return spawn(cmd, { shell: true, cwd, env, detached: !win, windowsHide: true });
}
const resolveCwd = (c?: string): string => { if (c) { try { const r = path.resolve(String(c)); if (fs.statSync(r).isDirectory()) return r; } catch { /* pakai ROOT */ } } return ROOT; };

export function start(o: { cmd: string; cwd?: string; env?: Record<string, string>; src?: string; shell?: string }): { job?: string; error?: string } {
  const cmd = String(o.cmd || '');
  const bad = guard(cmd); if (bad) return { error: bad };
  if ([...JOBS.values()].filter(j => !j.done).length >= MAX_JOBS) return { error: 'Terlalu banyak tugas berjalan (maks ' + MAX_JOBS + ')' };
  const id = Date.now().toString(36) + Math.random().toString(36).slice(2, 8), cwd = resolveCwd(o.cwd), tg = 'job:' + id.slice(-4);
  const j: Job = { id, cmd: cmd.slice(0, 300), cwd, src: String(o.src || 'app'), so: '', se: '', code: null, done: false, t0: Date.now(), t1: 0, kill() {}, write: () => false };
  JOBS.set(id, j);
  clog('I', tg, '$ ' + j.cmd + (cwd !== ROOT ? '   (di ' + cwd + ')' : ''));
  const p = spawnShell(cmd, cwd, childEnv(o.env), o.shell);
  j.child = p; j.kill = () => killTree(p);
  j.write = s => { try { return p.stdin!.write(s); } catch { return false; } };
  p.stdin?.on('error', () => {});
  const lb = { o: '', e: '' };
  const feed = (k: 'o' | 'e', dv: 'I' | 'W', c: unknown) => { lb[k] += c; const ps = lb[k].split(/\r?\n|\r/); lb[k] = ps.pop() || ''; ps.forEach(l => clog(lvOf(l, dv), tg, l)); };
  p.stdout?.on('data', c => { j.so = cap(j.so, c); feed('o', 'I', c); });
  p.stderr?.on('data', c => { j.se = cap(j.se, c); feed('e', 'W', c); });
  // Windows tidak meneruskan progress bar download ke pipe; beri tanda hidup agar tidak terlihat macet.
  let lastOut = Date.now();
  p.stdout?.on('data', () => (lastOut = Date.now())); p.stderr?.on('data', () => (lastOut = Date.now()));
  const mb = (n: number) => (n / 1048576).toFixed(1) + ' MB';
  const prev = new Map<string, { b: number; still: number }>();
  const watch = /hermes/i.test(cmd);
  const hb = /\b(install|npm\s+i\b|pip\b|irm\b|curl\b|wget\b|winget\b|pkg\b|apt(-get)?\b|brew\b|git\s+clone)/i.test(cmd)
    ? setInterval(() => {
        if (Date.now() - lastOut < 9000) return;
        const s = Math.round((Date.now() - j.t0) / 1000);
        let line = '… masih berjalan (' + s + ' dtk), sedang mengunduh/memasang, harap tunggu';
        if (watch) { // laporkan ukuran unduhan/clone dan kecepatannya
          const parts = peekDownloads().map(d => {
            const p = prev.get(d.name), delta = p ? d.bytes - p.b : 0, still = p && delta === 0 ? p.still + 1 : 0;
            prev.set(d.name, { b: d.bytes, still });
            return d.name.replace(/^\.?(hermes-)?/, '') + ': ' + mb(d.bytes) + (p ? (delta > 0 ? ' (+' + mb(delta) + '/10 dtk)' : still >= 3 ? ' (tidak bertambah ' + still * 10 + ' dtk: jaringan lambat/terblokir?)' : ' (tetap)') : '');
          });
          if (parts.length) line = '… [' + s + ' dtk] ' + parts.join(' | ');
        }
        j.so = cap(j.so, '\n' + line + '\n'); clog('I', tg, line); lastOut = Date.now();
      }, 10000) : null;
  const tm = setTimeout(() => { j.se += '\n[dihentikan: melewati ' + Math.round(JOB_MS / 60000) + ' menit]'; j.kill(); }, JOB_MS);
  const fin = (code: number | null) => {
    if (j.done) return; j.done = true; j.code = code; j.t1 = Date.now(); clearTimeout(tm); if (hb) clearInterval(hb);
    if (lb.o) clog(lvOf(lb.o, 'I'), tg, lb.o); if (lb.e) clog(lvOf(lb.e, 'W'), tg, lb.e);
    clog(code === 0 ? 'OK' : 'E', tg, (code === 0 ? 'selesai' : 'berhenti dengan kode ' + code) + ' (' + ((j.t1 - j.t0) / 1000).toFixed(1) + ' dtk)');
    setTimeout(() => JOBS.delete(id), 15 * 60000).unref?.();
  };
  p.on('close', fin);
  p.on('error', e => { j.se += String(e.message); fin(127); });
  return { job: id };
}

export const get = (id: string): Job | undefined => JOBS.get(id);
export const view = (j: Job) => j.done
  ? { done: true, stdout: j.so, stderr: j.se, code: j.code, ms: j.t1 - j.t0 }
  : { done: false, size: j.so.length + j.se.length, ms: Date.now() - j.t0, stdout: j.so.slice(-20000), stderr: j.se.slice(-20000) };
export const list = () => [...JOBS].map(([id, j]) => ({ id, cmd: j.cmd, src: j.src, done: j.done, code: j.code, ms: (j.t1 || Date.now()) - j.t0 }));

/** Jalankan sekali, tunggu hasil (kompatibel /exec lama, batas 120 dtk). */
export function runOnce(cmd: string, cwd?: string, ms = 120000): Promise<{ stdout?: string; stderr?: string; code?: number | null; error?: string }> {
  return new Promise(ok => {
    const bad = guard(cmd); if (bad) return ok({ error: bad });
    const p = spawnShell(String(cmd), resolveCwd(cwd), childEnv());
    let so = '', se = '', done = false;
    const kill = setTimeout(() => { killTree(p); se += '\n[dihentikan: melewati ' + ms / 1000 + ' detik]'; }, ms);
    const fin = (code: number | null) => { if (done) return; done = true; clearTimeout(kill); ok({ stdout: so, stderr: se, code }); };
    p.stdout?.on('data', c => (so = cap(so, c))); p.stderr?.on('data', c => (se = cap(se, c)));
    p.on('close', fin); p.on('error', e => { se += String(e.message); fin(127); });
  });
}

/** Jalankan agent CLI dengan prompt lewat env NUS_GOAL (aman dari masalah tanda kutip). */
export function agentRun(cmdTpl: string, prompt: string, cwd?: string, env?: Record<string, string>, viaWsl = false): Promise<string> {
  return new Promise((ok, no) => {
    const win = process.platform === 'win32';
    if (win) prompt = prompt.replace(/\r?\n/g, ' ').replace(/"/g, "'");
    let cmd = String(cmdTpl).replace(/\{goal\}/g, win ? '"%NUS_GOAL%"' : '"$NUS_GOAL"');
    const e2: Record<string, string> = { ...(env || {}), NUS_GOAL: prompt };
    if (win && viaWsl) { // agent terpasang di WSL: kirim prompt & env lewat WSLENV
      cmd = 'wsl.exe -e bash -lc "' + String(cmdTpl).replace(/\{goal\}/g, '"$NUS_GOAL"').replace(/"/g, '\\"') + '"';
      e2.WSLENV = [...Object.keys(e2), ...(process.env.WSLENV ? [process.env.WSLENV] : [])].join(':');
    }
    const bad = guard(cmd); if (bad) return no(new Error(bad));
    const p = spawnShell(cmd, resolveCwd(cwd), childEnv(e2));
    let so = '', se = '';
    const tm = setTimeout(() => { killTree(p); no(new Error('agent melewati batas waktu')); }, JOB_MS);
    p.stdout?.on('data', c => (so = cap(so, c))); p.stderr?.on('data', c => (se = cap(se, c, 2e5)));
    p.on('error', e => { clearTimeout(tm); no(e); });
    p.on('close', code => { clearTimeout(tm); code === 0 || so.trim() ? ok(so) : no(new Error('kode ' + code + ' ' + se.slice(-200))); });
    p.stdin?.on('error', () => {}); p.stdin?.end();
  });
}
export const changeDir = (from: string, to: string, home: string): string | null => {
  const t = path.resolve(path.resolve(from || ROOT), String(to || '.').replace(/^~(?=$|[\\/])/, home));
  try { return fs.statSync(t).isDirectory() ? t : null; } catch { return null; }
};
