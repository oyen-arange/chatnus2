import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, ChildProcess } from 'node:child_process';
import { PROJECT_DIR, PORT, HOST } from './config';
import { clog } from './logs';

/** Rahasia internal per proses: hanya sidecar yang mengetahuinya (dikirim lewat env). */
export const INTERNAL = process.env.NUS_INTERNAL_SECRET || crypto.randomBytes(24).toString('hex');
export const SIDECAR_PORT = Number(process.env.SIDECAR_PORT) || PORT + 1;
const ENABLED = process.env.NUS_SIDECAR !== '0';
const st = { enabled: ENABLED, found: false, running: false, pid: 0, restarts: 0, bin: '', port: SIDECAR_PORT, note: '' };
let child: ChildProcess | null = null, stopping = false;

function findBin(): string | null {
  const ext = process.platform === 'win32' ? '.exe' : '';
  const arch = process.arch === 'x64' ? 'amd64' : process.arch;
  const os = process.platform === 'win32' ? 'windows' : process.platform;
  for (const n of ['nusproxy-' + os + '-' + arch + ext, 'nusproxy' + ext]) {
    const f = path.join(PROJECT_DIR, 'bin', n);
    if (fs.existsSync(f)) return f;
  }
  return null;
}

function launch(bin: string): void {
  const listen = (process.env.SIDECAR_HOST || '127.0.0.1') + ':' + SIDECAR_PORT;
  child = spawn(bin, [], { windowsHide: true, env: { ...process.env, IB_TOKEN: '', NUS_LISTEN: listen, NUS_NODE: 'http://127.0.0.1:' + PORT, NUS_INTERNAL: INTERNAL } });
  st.running = true; st.pid = child.pid || 0;
  const pipe = (lv: 'I' | 'E') => (c: Buffer) => String(c).split(/\r?\n/).filter(Boolean).forEach(l => clog(lv, 'go', l.replace(/^\d{4}\/\d\d\/\d\d \d\d:\d\d:\d\d /, '')));
  child.stdout?.on('data', pipe('I')); child.stderr?.on('data', pipe('I'));
  child.on('error', e => { st.running = false; st.note = e.message; clog('E', 'go', 'gagal menjalankan sidecar: ' + e.message); });
  child.on('close', code => {
    st.running = false; st.pid = 0;
    if (stopping) return;
    clog('W', 'go', 'sidecar berhenti (kode ' + code + ')');
    if (st.restarts < 5) { st.restarts++; setTimeout(() => launch(bin), 1000 * st.restarts); }
    else st.note = 'berhenti berulang kali; jalur Node dipakai';
  });
}

export function start(): void {
  if (!ENABLED) { st.note = 'dimatikan (NUS_SIDECAR=0)'; return; }
  const bin = findBin();
  if (!bin) { st.note = 'biner belum ada: jalankan "npm run build:go" (butuh Go) atau pakai jalur Node'; clog('I', 'go', 'Sidecar Go tidak ditemukan; memakai jalur streaming Node. ' + st.note); return; }
  st.found = true; st.bin = bin; launch(bin);
  clog('OK', 'go', 'Sidecar streaming Go dijalankan: http://' + (HOST === '0.0.0.0' ? 'localhost' : '127.0.0.1') + ':' + SIDECAR_PORT + '/v1');
}
export function stop(): void { stopping = true; try { child?.kill(); } catch { /* sudah mati */ } }
export const status = () => ({ ...st, url: st.running ? 'http://127.0.0.1:' + SIDECAR_PORT + '/v1' : '' });
