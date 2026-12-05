import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { BOOT, ROOT } from './config';

export type ShellKind = 'cmd' | 'powershell' | 'bash' | 'zsh' | 'sh';
export interface Env {
  ok: true; name: string; root: string; v: number; platform: NodeJS.Platform; arch: string; node: string;
  shell: string; shellKind: ShellKind; termux: boolean; wsl: boolean; os: 'windows' | 'macos' | 'linux' | 'android';
  pkg: string; rel: string; host: string; user: string; home: string; up: number;
}

export function detectEnv(): Env {
  const p = process.platform;
  const termux = /com\.termux/.test(process.env.PREFIX || '') || !!process.env.TERMUX_VERSION || fs.existsSync('/data/data/com.termux');
  let wsl = false;
  if (p === 'linux') { try { wsl = /microsoft/i.test(fs.readFileSync('/proc/version', 'utf8')); } catch { /* bukan WSL */ } }
  let user = '', home = '';
  try { user = os.userInfo().username; home = os.homedir(); } catch { /* ok */ }
  const shell = p === 'win32' ? (process.env.ComSpec || 'cmd.exe') : (process.env.SHELL || '/bin/sh');
  const base = shell.split(/[\\/]/).pop()!.toLowerCase();
  const shellKind: ShellKind = p === 'win32' ? 'cmd' : base.includes('zsh') ? 'zsh' : base.includes('bash') ? 'bash' : 'sh';
  const osName = termux ? 'android' : p === 'win32' ? 'windows' : p === 'darwin' ? 'macos' : 'linux';
  const pkg = termux ? 'pkg' : p === 'win32' ? 'winget' : p === 'darwin' ? 'brew' : fs.existsSync('/usr/bin/apt') ? 'apt' : fs.existsSync('/usr/bin/dnf') ? 'dnf' : fs.existsSync('/usr/bin/pacman') ? 'pacman' : 'apt';
  return {
    ok: true, name: 'ChatNUS Backend', root: ROOT, v: 4, platform: p, arch: process.arch, node: process.version,
    shell, shellKind, termux, wsl, os: osName, pkg, rel: os.release(), host: os.hostname(), user, home, up: Math.round((Date.now() - BOOT) / 1000)
  };
}

/** Cek biner ada di PATH tanpa shell-injection (nama divalidasi). */
function whichOnce(bin: string): Promise<string | null> {
  return new Promise(ok => {
    if (!/^[\w.@+-]{1,64}$/.test(bin)) return ok(null);
    const win = process.platform === 'win32';
    const p = win ? spawn('where', [bin], { windowsHide: true }) : spawn('sh', ['-c', 'command -v "$1"', 'sh', bin]);
    let out = '';
    p.stdout.on('data', c => (out += c));
    p.on('error', () => ok(null));
    p.on('close', code => ok(code === 0 && out.trim() ? out.trim().split(/\r?\n/)[0] : null));
  });
}

// ---------- Windows: deteksi WSL / Git Bash untuk installer berbasis bash ----------
const sh = (cmd: string, args: string[], ms = 15000): Promise<{ code: number | null; out: string }> =>
  new Promise(ok => {
    let out = '';
    const c = spawn(cmd, args, { windowsHide: true });
    const t = setTimeout(() => { try { c.kill(); } catch { /* ok */ } ok({ code: null, out }); }, ms);
    c.stdout.on('data', d => (out += d));
    c.on('error', () => { clearTimeout(t); ok({ code: null, out }); });
    c.on('close', code => { clearTimeout(t); ok({ code, out: out.replace(/\0/g, '') }); });
  });

export type WinBash = { kind: 'wsl' } | { kind: 'gitbash'; path: string } | null;
let wbCache: { t: number; v: Promise<WinBash> } | null = null;
export function winBash(): Promise<WinBash> {
  if (process.platform !== 'win32') return Promise.resolve(null);
  if (wbCache && Date.now() - wbCache.t < 60000) return wbCache.v;
  const v = (async (): Promise<WinBash> => {
    const w = await sh('wsl.exe', ['-e', 'sh', '-c', 'echo ok']);
    if (w.code === 0 && /ok/.test(w.out)) return { kind: 'wsl' };
    const c = [process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA && process.env.LOCALAPPDATA + '\\Programs']
      .filter(Boolean).map(b => b + '\\Git\\bin\\bash.exe').find(f => fs.existsSync(f));
    return c ? { kind: 'gitbash', path: c } : null;
  })();
  wbCache = { t: Date.now(), v };
  return v;
}
/** Daftar biner yang ada di dalam WSL (satu panggilan untuk semua). */
export async function wslList(bins: string[]): Promise<Set<string>> {
  const ok = bins.filter(b => /^[\w.@+-]{1,64}$/.test(b));
  const r = await sh('wsl.exe', ['-e', 'bash', '-lc', 'for b in ' + ok.join(' ') + '; do command -v "$b" >/dev/null 2>&1 && echo "$b"; done']);
  return new Set(r.out.split(/\r?\n/).map(s => s.trim()).filter(Boolean));
}
export const wslHas = async (bin: string): Promise<boolean> => (await wslList([bin])).has(bin);
/** Ada di PATH, atau (Windows) ada di dalam WSL. */
export async function probe(bin: string): Promise<string | null> {
  const w = await which(bin);
  if (w) return w;
  if (process.platform === 'win32' && (await winBash())?.kind === 'wsl' && (await wslHas(bin))) return 'wsl:' + bin;
  return null;
}

/** Muat ulang PATH Windows dari registri (installer baru mengubah PATH, proses ini masih memakai yang lama). */
let pathAt = 0;
export async function refreshPath(): Promise<void> {
  if (process.platform !== 'win32' || Date.now() - pathAt < 5000) return;
  pathAt = Date.now();
  const r = await sh('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command',
    "[Environment]::GetEnvironmentVariable('Path','Machine')+';'+[Environment]::GetEnvironmentVariable('Path','User')"], 10000);
  const ex = (s: string) => s.replace(/%([^%]+)%/g, (m, n) => process.env[n] || m);
  const cur = (process.env.PATH || process.env.Path || '').split(';').filter(Boolean), seen = new Set(cur.map(x => x.toLowerCase()));
  for (const e of r.out.split(';').map(s => ex(s.trim())).filter(Boolean)) if (!seen.has(e.toLowerCase())) { cur.push(e); seen.add(e.toLowerCase()); }
  process.env.PATH = cur.join(';');
}
function knownDirs(): string[] {
  const la = process.env.LOCALAPPDATA, ap = process.env.APPDATA, hm = os.homedir();
  return [la && path.join(la, 'hermes', 'bin'), ap && path.join(ap, 'npm'), path.join(hm, '.local', 'bin'), la && path.join(la, 'Programs', 'opencode')].filter(Boolean) as string[];
}
export async function which(bin: string): Promise<string | null> {
  const r = await whichOnce(bin);
  if (r || process.platform !== 'win32') return r;
  await refreshPath();
  const r2 = await whichOnce(bin);
  if (r2) return r2;
  for (const d of knownDirs()) for (const e of ['.exe', '.cmd', '.bat']) { const f = path.join(d, bin + e); if (fs.existsSync(f)) return f; }
  return null;
}
