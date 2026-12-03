import fs from 'node:fs';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { BOOT, ROOT } from './config';

export type ShellKind = 'cmd' | 'powershell' | 'bash' | 'zsh' | 'sh';
export interface Env {
  ok: true; name: string; root: string; v: number; platform: NodeJS.Platform; arch: string; node: string;
  shell: string; shellKind: ShellKind; termux: boolean; wsl: boolean; os: 'windows' | 'macos' | 'linux' | 'android';
  pkg: string; host: string; user: string; home: string; up: number;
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
    shell, shellKind, termux, wsl, os: osName, pkg, host: os.hostname(), user, home, up: Math.round((Date.now() - BOOT) / 1000)
  };
}

/** Cek biner ada di PATH tanpa shell-injection (nama divalidasi). */
export function which(bin: string): Promise<string | null> {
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
