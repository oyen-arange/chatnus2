import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { SKILLS_DIR, JOB_MS } from './config';
import { open } from './store';
import { clog } from './logs';
import { stripAnsi } from './util';

const state = open('skills.json', { enabled: {} as Record<string, boolean> });
const NAME = /^[a-z0-9][a-z0-9_-]{0,62}$/;
const RUNNERS: Record<string, string> = { js: 'node', mjs: 'node', py: 'python', sh: 'bash', ps1: 'powershell', cmd: 'cmd' };
export const validName = (n: string): boolean => NAME.test(n);
export const safeName = (n: string): string => String(n).toLowerCase().replace(/[^a-z0-9_-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 63);
const dirOf = (n: string): string | null => (NAME.test(n) ? path.join(SKILLS_DIR, n) : null);

function parse(md: string): { meta: Record<string, string>; body: string } {
  const m = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/.exec(md);
  if (!m) return { meta: {}, body: md };
  const meta: Record<string, string> = {};
  for (const l of m[1].split(/\r?\n/)) { const k = /^([\w-]+)\s*:\s*(.*)$/.exec(l); if (k) meta[k[1]] = k[2].replace(/^["']|["']$/g, ''); }
  return { meta, body: m[2] };
}
const runnerFile = (d: string): string | null => {
  try { return fs.readdirSync(d).find(f => /^run\.(js|mjs|py|sh|ps1|cmd)$/.test(f)) || null; } catch { return null; }
};

export function list() {
  const out: any[] = [];
  for (const n of fs.readdirSync(SKILLS_DIR)) {
    const d = path.join(SKILLS_DIR, n), f = path.join(d, 'SKILL.md');
    if (!NAME.test(n) || !fs.existsSync(f)) continue;
    const { meta } = parse(fs.readFileSync(f, 'utf8'));
    let source: any = null;
    try { source = JSON.parse(fs.readFileSync(path.join(d, '.nus-source.json'), 'utf8')); } catch { /* lokal */ }
    out.push({ name: n, description: meta.description || '', enabled: state.data.enabled[n] !== false, runner: runnerFile(d), source: source ? { repo: source.repo, dir: source.dir, branch: source.branch, installedAt: source.installedAt } : null });
  }
  return out;
}
export function read(n: string) {
  const d = dirOf(n); if (!d) return null;
  try {
    const { meta, body } = parse(fs.readFileSync(path.join(d, 'SKILL.md'), 'utf8'));
    const rf = runnerFile(d);
    return { name: n, description: meta.description || '', body, enabled: state.data.enabled[n] !== false, runner: rf, code: rf ? fs.readFileSync(path.join(d, rf), 'utf8') : '' };
  } catch { return null; }
}
export function write(n: string, description: string, body: string, runner?: { ext: string; code: string }): string | null {
  const d = dirOf(n); if (!d) return 'Nama skill harus huruf kecil/angka/-/_ (maks 63 karakter)';
  fs.mkdirSync(d, { recursive: true });
  const desc = String(description || '').replace(/[\r\n]+/g, ' ').trim();
  fs.writeFileSync(path.join(d, 'SKILL.md'), `---\nname: ${n}\ndescription: ${desc}\n---\n${String(body || '').trim()}\n`);
  if (runner && runner.code != null) {
    if (!RUNNERS[runner.ext]) return 'Jenis runner tidak didukung: ' + runner.ext;
    for (const f of fs.readdirSync(d)) if (/^run\./.test(f)) fs.rmSync(path.join(d, f));
    if (runner.code.trim()) fs.writeFileSync(path.join(d, 'run.' + runner.ext), runner.code);
  }
  return null;
}
export const remove = (n: string): boolean => { const d = dirOf(n); if (!d || !fs.existsSync(d)) return false; fs.rmSync(d, { recursive: true, force: true }); delete state.data.enabled[n]; state.save(); return true; };
export const toggle = (n: string, on: boolean): void => { state.data.enabled[n] = on; state.save(); };

/** Impor SKILL.md dari URL https (github/raw/gist saja, maks 200 KB). */
export async function install(url: string, as?: string): Promise<{ name?: string; error?: string }> {
  let u: URL; try { u = new URL(url); } catch { return { error: 'URL tidak valid' }; }
  if (u.protocol !== 'https:' || !/^(raw\.githubusercontent\.com|github\.com|gist\.githubusercontent\.com)$/.test(u.host)) return { error: 'Hanya github.com / raw.githubusercontent.com / gist' };
  if (u.host === 'github.com') u = new URL(u.href.replace('github.com', 'raw.githubusercontent.com').replace('/blob/', '/'));
  const r = await fetch(u, { signal: AbortSignal.timeout(15000) });
  if (!r.ok) return { error: 'Gagal mengunduh: HTTP ' + r.status };
  const md = (await r.text()).slice(0, 200000), { meta, body } = parse(md);
  const name = (as || meta.name || path.basename(u.pathname, '.md')).toLowerCase().replace(/[^a-z0-9_-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 63);
  const err = write(name, meta.description || '', body);
  return err ? { error: err } : { name };
}

/** Eksekusi skill (tanpa shell): jalankan run.* dengan interpreter yang sesuai. */
export function run(n: string, args: string[] = [], input = ''): Promise<{ stdout: string; stderr: string; code: number | null; ms: number } | { error: string }> {
  return new Promise(ok => {
    const d = dirOf(n), rf = d && runnerFile(d);
    if (!d || !rf) return ok({ error: 'Skill tidak punya skrip run.* (hanya instruksi)' });
    const ext = rf.split('.').pop()!;
    let bin = RUNNERS[ext]; const a = args.map(String).slice(0, 20);
    let argv = [path.join(d, rf), ...a];
    if (ext === 'js' || ext === 'mjs') bin = process.execPath;
    if (ext === 'py' && process.platform !== 'win32') bin = 'python3';
    if (ext === 'ps1') argv = ['-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ...argv];
    if (ext === 'cmd') argv = ['/d', '/c', ...argv];
    const env = { ...process.env, SKILL_NAME: n, SKILL_DIR: d, SKILL_INPUT: input, SKILL_ARGS_JSON: JSON.stringify(a) } as NodeJS.ProcessEnv;
    delete env.IB_TOKEN;
    const t0 = Date.now(); let so = '', se = '', done = false;
    clog('I', 'skill:' + n, '$ ' + bin + ' ' + rf + (a.length ? ' ' + a.join(' ') : ''));
    const p = spawn(bin, argv, { cwd: d, env, windowsHide: true });
    const tm = setTimeout(() => { p.kill('SIGKILL'); se += '\n[dihentikan: melewati batas waktu]'; }, Math.min(JOB_MS, 120000));
    const fin = (code: number | null) => {
      if (done) return; done = true; clearTimeout(tm);
      clog(code === 0 ? 'OK' : 'E', 'skill:' + n, 'selesai kode ' + code + ' (' + (Date.now() - t0) + ' ms)');
      ok({ stdout: stripAnsi(so).slice(-1e6), stderr: stripAnsi(se).slice(-2e5), code, ms: Date.now() - t0 });
    };
    p.stdout.on('data', c => (so += c)); p.stderr.on('data', c => (se += c));
    p.on('error', e => { se += e.message; fin(127); }); p.on('close', fin);
    p.stdin.on('error', () => {}); p.stdin.end(input);
  });
}

/** Skill aktif untuk dikirim ke AI di chat: nama, deskripsi, dan isi instruksi (dibatasi agar hemat token). */
export function bundle(): { name: string; description: string; text: string }[] {
  let total = 0; const out: { name: string; description: string; text: string }[] = [];
  for (const s of list().filter(x => x.enabled)) {
    const body = (read(s.name)?.body || '').trim().slice(0, 5000);
    if (total + body.length > 15000) break;
    total += body.length; out.push({ name: s.name, description: s.description, text: (s.description ? s.description + '\n' : '') + body });
  }
  return out;
}

/** Teks instruksi gabungan skill aktif (untuk disuntik ke system prompt gateway). */
export function prompt(names?: string[] | true): string {
  const sel = list().filter(s => s.enabled && (Array.isArray(names) ? names.includes(s.name) : true));
  return sel.map(s => `## Skill: ${s.name}\n${(read(s.name)?.body || '').trim().slice(0, 6000)}`).join('\n\n');
}
