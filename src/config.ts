import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';

// Muat .env sederhana (tanpa dependensi)
const PROJECT = path.resolve(__dirname, '..');
try {
  for (const l of fs.readFileSync(path.join(PROJECT, '.env'), 'utf8').split(/\r?\n/)) {
    const m = /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/.exec(l);
    if (m && !l.trim().startsWith('#') && process.env[m[1]] === undefined) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
  }
} catch { /* .env opsional */ }

export const PROJECT_DIR = PROJECT;
export const DATA_DIR = path.resolve(PROJECT, 'data');
export const PUBLIC_DIR = path.resolve(PROJECT, 'public');
export const SKILLS_DIR = path.resolve(process.env.IB_SKILLS || path.join(PROJECT, 'skills'));
export const ROOT = path.resolve(PROJECT, process.env.IB_ROOT || './workspace');
export const PORT = Number(process.env.PORT) || 8787;
export const HOST = process.env.HOST || '127.0.0.1';
export const SAFE_MODE = process.env.IB_SAFE_MODE !== '0';
export const TERMINAL_ON = process.env.IB_TERMINAL !== '0';
export const JOB_MS = (Number(process.env.IB_JOB_MINUTES) || 30) * 60000;
// Batas khusus jawaban agent (chat): lebih pendek agar tidak menunggu berpuluh menit bila agent menggantung
export const AGENT_MS = (Number(process.env.IB_AGENT_MINUTES) || 10) * 60000;
export const AGENT_IDLE_MS = (Number(process.env.IB_AGENT_IDLE_SECONDS) || 240) * 1000;
export const CORS_ORIGIN = process.env.CORS_ORIGIN || '*';
export const BOOT = Date.now();

fs.mkdirSync(DATA_DIR, { recursive: true });
fs.mkdirSync(ROOT, { recursive: true });
fs.mkdirSync(SKILLS_DIR, { recursive: true });

// Token admin: env > data/config.json > dibuat acak (tidak ada token bawaan yang tertanam)
const cfgFile = path.join(DATA_DIR, 'config.json');
let cfg: { token?: string; settings?: Record<string, unknown> } = {};
try { cfg = JSON.parse(fs.readFileSync(cfgFile, 'utf8')); } catch { /* baru */ }
export const TOKEN: string = process.env.IB_TOKEN || cfg.token || 'ib_' + crypto.randomBytes(16).toString('hex');
if (!process.env.IB_TOKEN && cfg.token !== TOKEN) {
  cfg.token = TOKEN;
  fs.writeFileSync(cfgFile, JSON.stringify(cfg, null, 2), { mode: 0o600 });
}
