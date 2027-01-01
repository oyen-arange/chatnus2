/**
 * Integrasi opsional engine Rust Alight Motion (`alight-motion/native`).
 * Bila biner hasil `cargo build --release` ada, server memakainya untuk membangun XML.
 * Bila belum ada (Rust belum terpasang), server memakai implementasi TypeScript di alightxml.ts.
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { PROJECT_DIR } from './config';

const exe = process.platform === 'win32' ? '.exe' : '';
const candidates = [
  path.join(PROJECT_DIR, 'alight-motion', 'native', 'target', 'release', 'alight-motion-native' + exe),
  path.join(PROJECT_DIR, 'alight-motion', 'native', 'target', 'debug', 'alight-motion-native' + exe),
  path.join(PROJECT_DIR, 'bin', 'alight-motion-native' + exe)
];

export function binaryPath(): string | null {
  for (const p of candidates) {
    try { if (fs.existsSync(p) && fs.statSync(p).isFile()) return p; } catch { /* lanjut */ }
  }
  return null;
}

export function status(): { available: boolean; binary: string | null; source: string } {
  const bin = binaryPath();
  return { available: !!bin, binary: bin ? path.relative(PROJECT_DIR, bin).split(path.sep).join('/') : null, source: 'alight-motion/native (Rust)' };
}

export interface NativeXml { xml: string; filename?: string }

/** Jalankan `alight-motion-native xml`, kirim proyek lewat stdin, batas 8 detik. */
export function tryXml(project: unknown, presetId: string): Promise<NativeXml | null> {
  const bin = binaryPath();
  if (!bin) return Promise.resolve(null);
  return new Promise(resolve => {
    try {
      const child = execFile(bin, ['xml', '--preset', String(presetId || '5mb')], { timeout: 8000, maxBuffer: 16 * 1024 * 1024, windowsHide: true }, (err, stdout, stderr) => {
        if (err) {
          console.warn('[alight] engine Rust gagal, memakai TypeScript: ' + String(stderr || err.message || err).slice(0, 200));
          return resolve(null);
        }
        const out = String(stdout || '').trim();
        if (!out || !out.includes('<alightmotion')) return resolve(null);
        let xml = out, filename: string | undefined;
        try {
          const j = JSON.parse(out);
          if (j && typeof j.xml === 'string') { xml = j.xml; filename = j.filename; }
        } catch { /* keluaran XML mentah */ }
        resolve(xml.includes('<alightmotion') ? { xml, filename } : null);
      });
      child.stdin?.end(JSON.stringify({ project, preset: String(presetId || '5mb') }));
    } catch {
      resolve(null);
    }
  });
}
