#!/usr/bin/env node
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import zlib from 'node:zlib';
import { PORT, HOST, TOKEN, ROOT, PUBLIC_DIR, SAFE_MODE, TERMINAL_ON, DATA_DIR, PROJECT_DIR } from './config';
import { Req, Res, send, readBody, cors, bearer, safeEq, errMsg, isLoopback } from './util';
import * as logs from './logs';
import * as term from './terminal';
import * as q from './quota';
import * as saver from './tokensaver';
import * as sk from './skills';
import * as ag from './agents';
import * as g from './gateway';
import * as cfg from './agentcfg';
import * as meter from './meter';
import * as hub from './hub';
import * as sidecar from './sidecar';
import { PROVIDERS, AGENT_MAP, GENERIC_MAP } from './catalog';
import { detectEnv, probe } from './platform';
import { flushAll } from './store';
import { museApi, initMuse } from './muse';
import { ALIGHT_PRESETS, findPreset, computeBitrate, buildAlightXml } from './alightxml';
import * as alightNative from './alightnative';

logs.hookConsole();
const legacyToken = 'ib_8f4a92c1' + 'e7b30d56a29f4e18c70b3d62';
const MT: Record<string, string> = { html: 'text/html; charset=utf-8', css: 'text/css; charset=utf-8', js: 'text/javascript; charset=utf-8', json: 'application/json; charset=utf-8', txt: 'text/plain; charset=utf-8', md: 'text/markdown; charset=utf-8', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', ico: 'image/x-icon', webp: 'image/webp', csv: 'text/csv; charset=utf-8', pdf: 'application/pdf', mp3: 'audio/mpeg', wav: 'audio/wav', mp4: 'video/mp4', webm: 'video/webm' };

// Hanya peminta dari komputer ini dengan Host localhost yang dianggap tepercaya (anti DNS-rebinding)
const trusted = (req: Req): boolean => isLoopback(req.socket.remoteAddress) && /^(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(String(req.headers.host || ''));
const inside = (root: string, rel: string): string | null => { const f = path.resolve(root, String(rel || '')); return f === root || f.startsWith(root + path.sep) ? f : null; };
const qs = (req: Req): URLSearchParams => new URL(req.url || '/', 'http://x').searchParams;

function serveStatic(req: Req, res: Res, url: string): void {
  let rel = decodeURIComponent(url === '/' ? '/index.html' : url);
  const f = inside(PUBLIC_DIR, '.' + rel);
  if (!f || !fs.existsSync(f) || !fs.statSync(f).isFile()) { res.writeHead(404, cors); return void res.end('Not found'); }
  const ext = path.extname(f).slice(1).toLowerCase();
  const h: Record<string, string> = { 'Content-Type': MT[ext] || 'application/octet-stream', 'Cache-Control': ext === 'html' ? 'no-cache' : 'public, max-age=3600', 'X-Content-Type-Options': 'nosniff' };
  if (ext === 'html') {
    // Sisipkan alamat & token hanya untuk pemanggil lokal tepercaya; akses jarak jauh memasukkan token sendiri.
    let html = fs.readFileSync(f, 'utf8');
    // Penambah CatsLoveCut Android (fallback unduh GitHub + auto-buka setelah install),
    // disisipkan sebagai file eksternal agar payload UI 2.1.3 tetap utuh.
    if (!/clc-android\.js/.test(html)) {
      html = html.replace('<script>window.__NUS_BOOT=null;</script>',
        '<script>window.__NUS_BOOT=null;</script><script defer src="/clc-android.js?v=2.1.11"></script>');
    }
    const boot = trusted(req) ? { url: 'http://' + req.headers.host, token: TOKEN } : { url: '', token: '' };
    html = html.split(legacyToken).join(boot.token).replace('window.__NUS_BOOT=null;', 'window.__NUS_BOOT=' + JSON.stringify(boot).replace(/</g, '\\u003c') + ';');
    const buf = Buffer.from(html);
    if (/\bgzip\b/.test(String(req.headers['accept-encoding'] || ''))) { res.writeHead(200, { ...h, 'Content-Encoding': 'gzip', Vary: 'Accept-Encoding' }); return void res.end(zlib.gzipSync(buf, { level: 5 })); }
    res.writeHead(200, { ...h, 'Content-Length': buf.length }); return void res.end(buf);
  }
  res.writeHead(200, h); fs.createReadStream(f).pipe(res);
}

// ---- CatsLoveCut: peluncur aplikasi desktop yang digabung di paket npm ----
function clcCandidates(): string[] {
  const out: string[] = [];
  const push = (p?: string | null) => { if (p) { const x = path.resolve(p); if (!out.includes(x)) out.push(x); } };
  push(process.env.CATSLOVECUT_EXE);
  // Paket npm: <package>/catslovecut-app/CatsLoveCut.exe (dist/server.js -> ../)
  push(path.join(PROJECT_DIR, 'catslovecut-app', 'CatsLoveCut.exe'));
  // Checkout/source: <repo>/Run/CatsLoveCut.exe atau <repo>/app/...
  push(path.join(PROJECT_DIR, '..', 'CatsLoveCut', 'Run', 'CatsLoveCut.exe'));
  push(path.join(PROJECT_DIR, '..', 'CatsLoveCut', 'CatsLoveCut.exe'));
  const home = os.homedir();
  push(path.join(home, 'CatsLoveCut', 'Run', 'CatsLoveCut.exe'));
  push(path.join(home, 'CatsLoveCut', 'CatsLoveCut.exe'));
  const local = process.env.LOCALAPPDATA || path.join(home, 'AppData', 'Local');
  push(path.join(local, 'CatsLoveCut', 'Run', 'CatsLoveCut.exe'));
  push(path.join(local, 'Programs', 'CatsLoveCut', 'CatsLoveCut.exe'));
  return out;
}
function clcFindExe(): string | null {
  return clcCandidates().find((f) => { try { return fs.existsSync(f) && fs.statSync(f).isFile(); } catch { return false; } }) || null;
}

// ---- Android/Termux: paket yang mungkin dipakai CatsLoveCut ----
const CLC_ANDROID_PKGS = ['com.catslovecut.editor', 'app.schnitt', 'app.absentmotion', 'com.coflyn.motive'];
// Fallback: rebrand/upgrade bisa mengganti applicationId (mis. CatloversEditing = app.schnitt).
const CLC_PKG_RE = /(?:^|\s)package:([A-Za-z0-9_.]*(?:schnitt|absent|catslove|catlover|coflyn|motive)[A-Za-z0-9_.]*)/i;
function clcTermuxEnv(): NodeJS.ProcessEnv {
  const prefix = process.env.PREFIX || '/data/data/com.termux/files/usr';
  return {
    ...process.env,
    PATH: [path.join(prefix, 'bin'), '/system/bin', '/system/xbin', process.env.PATH || ''].filter(Boolean).join(path.delimiter),
    ANDROID_ROOT: process.env.ANDROID_ROOT || '/system',
    ANDROID_DATA: process.env.ANDROID_DATA || '/data',
  };
}
function clcRun(cmd: string, args: string[], timeoutMs = 20000): Promise<{ code: number | null; out: string }> {
  return new Promise((resolve) => {
    let out = '';
    let done = false;
    let child: ReturnType<typeof spawn>;
    try { child = spawn(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'], env: clcTermuxEnv() }); }
    catch (e) { return resolve({ code: -1, out: errMsg(e) }); }
    const timer = setTimeout(() => { try { child.kill('SIGKILL'); } catch { /* noop */ } }, timeoutMs);
    child.stdout?.on('data', (b) => { out += String(b); });
    child.stderr?.on('data', (b) => { out += String(b); });
    child.on('error', (e) => { if (!done) { done = true; clearTimeout(timer); resolve({ code: -1, out: errMsg(e) }); } });
    child.on('close', (code) => { if (!done) { done = true; clearTimeout(timer); resolve({ code, out: out.slice(-1200) }); } });
  });
}
async function clcAndroidInstalledPkg(): Promise<string | null> {
  for (const pkg of CLC_ANDROID_PKGS) {
    const r = await clcRun('pm', ['list', 'packages', pkg]);
    if (r.code === 0 && r.out.split(/\r?\n/).some((l) => l.trim() === 'package:' + pkg)) return pkg;
  }
  // Fallback: daftar semua paket, cari nama yang mengandung kata kunci rebrand.
  const all = await clcRun('pm', ['list', 'packages']);
  if (all.code === 0) {
    const m = CLC_PKG_RE.exec(all.out);
    if (m) return m[1];
  }
  return null;
}
async function clcWaitInstalled(timeoutMs = 180000, intervalMs = 2500): Promise<string | null> {
  const until = Date.now() + Math.max(0, timeoutMs);
  while (Date.now() < until) {
    const pkg = await clcAndroidInstalledPkg();
    if (pkg) return pkg;
    await new Promise((r) => setTimeout(r, intervalMs));
  }
  return await clcAndroidInstalledPkg();
}
async function clcDeviceInfo(): Promise<{ abi: string; abilist: string[]; android: string; sdk: number; dataFreeMB: number | null }> {
  const props = await clcRun('getprop', []);
  const get = (key: string): string => {
    const m = new RegExp('\\[' + key.replace(/\./g, '\\.') + '\\]: \\[(.*?)\\]').exec(props.out);
    return m ? m[1] : '';
  };
  const abi = get('ro.product.cpu.abi');
  const abilist = (get('ro.product.cpu.abilist') || abi).split(',').map((s) => s.trim()).filter(Boolean);
  const android = get('ro.build.version.release');
  const sdk = Number(get('ro.build.version.sdk')) || 0;
  let dataFreeMB: number | null = null;
  try {
    const df = await clcRun('df', ['-k', '/data']);
    const line = df.out.split(/\r?\n/).find((l) => /\/data\s*$/.test(l.trim())) || df.out.trim().split(/\r?\n/).pop() || '';
    const cols = line.trim().split(/\s+/);
    const availKb = Number(cols[3]);
    if (Number.isFinite(availKb)) dataFreeMB = Math.round(availKb / 1024);
  } catch { /* df opsional */ }
  return { abi, abilist, android, sdk, dataFreeMB };
}
async function clcAndroidLaunch(pkg: string): Promise<boolean> {
  // Komponen eksplisit yang diketahui. Nama kelas activity bisa berbeda dari applicationId
  // (CatloversEditing: applicationId app.schnitt, kelas activity app.absentmotion.*).
  const explicit: string[] = [];
  if (pkg === 'com.catslovecut.editor') explicit.push('com.catslovecut.editor/.MainActivity');
  if (pkg === 'app.schnitt') {
    explicit.push('app.schnitt/app.absentmotion.MainActivity');
    explicit.push('app.schnitt/app.absentmotion.IconOriginal');
  }
  if (pkg === 'app.absentmotion') explicit.push('app.absentmotion/app.absentmotion.MainActivity');
  for (const comp of explicit) {
    const a = await clcRun('am', ['start', '--user', '0', '-f', '0x10000000', '-n', comp]);
    if (a.code === 0 && /Starting|Status:\s*ok|completed|Warning/i.test(a.out) &&
        !/SecurityException|Permission Denial|does not exist|Error:|Exception occurred/i.test(a.out)) return true;
  }
  // Temukan activity LAUNCHER secara dinamis lalu mulai.
  const res = await clcRun('cmd', ['package', 'resolve-activity', '--brief', pkg]);
  const line = res.out.split(/\r?\n/).map((s) => s.trim()).find((s) => s.includes('/') && !s.startsWith('name='));
  if (line) {
    const a = await clcRun('am', ['start', '--user', '0', '-f', '0x10000000', '-n', line]);
    if (a.code === 0 && !/SecurityException|Permission Denial|Exception occurred/i.test(a.out)) return true;
  }
  // Fallback paling umum: monkey meniru ketukan ikon launcher.
  const m = await clcRun('monkey', ['-p', pkg, '-c', 'android.intent.category.LAUNCHER', '1']);
  return m.code === 0;
}
function clcApkBlocked(name: string, size: number): boolean {
  // CatloversEditing 5.38.4 (applicationId app.schnitt) — APK debug 176.421.971 byte,
  // minSdk 33: installer menolak di Android < 13 ("Masalah saat mengurai paket").
  if (size === 176421971) return true;
  return /catlovers|schnitt/i.test(name);
}
function clcApkScore(name: string): number {
  let s = 0;
  if (/android8|minsdk26|arm64/i.test(name)) s += 100;
  if (/cats?love/i.test(name)) s += 20;
  if (/release/i.test(name)) s += 10;
  if (/debug/i.test(name)) s -= 15;
  return s;
}
function clcFindApk(): string | null {
  const fromEnv = (process.env.CATSLOVECUT_APK || '').trim();
  if (fromEnv) {
    const p = path.isAbsolute(fromEnv) ? fromEnv : path.resolve(PROJECT_DIR, fromEnv);
    try { if (fs.statSync(p).isFile() && /\.apk$/i.test(p)) return p; } catch { /* lanjut scan */ }
  }
  const home = os.homedir();
  const dirs = [
    path.join(PROJECT_DIR, 'catslovecut', 'android-install'),
    path.join(PROJECT_DIR, 'catslovecut'),
    path.join(home, 'CatsLoveCut', 'android-install'),
    path.join(home, 'storage', 'downloads'),
    path.join(home, 'storage', 'shared', 'Download'),
    path.join(home, 'Downloads'),
    path.join(home, 'Download'),
    path.join(home, 'downloads'),
    '/sdcard/Download',
    '/storage/emulated/0/Download',
    home,
  ];
  const found: { full: string; name: string }[] = [];
  const seen = new Set<string>();
  for (const d of dirs) {
    let names: string[] = [];
    try { names = fs.readdirSync(d); } catch { continue; }
    for (const n of names) {
      if (!/\.apk$/i.test(n)) continue;
      const full = path.join(d, n);
      if (seen.has(full)) continue;
      seen.add(full);
      try {
        const st = fs.statSync(full);
        if (!st.isFile()) continue;
        if (clcApkBlocked(n, st.size)) continue;
      } catch { continue; }
      found.push({ full, name: n });
    }
  }
  found.sort((a, b) => clcApkScore(b.name) - clcApkScore(a.name));
  return found[0]?.full || null;
}
async function clcOpenInstaller(apk: string): Promise<boolean> {
  // Termux:API -> membuka package installer dengan content URI (paling andal).
  let r = await clcRun('termux-open', [apk]);
  if (r.code === 0) return true;
  r = await clcRun('termux-open', ['--content-type', 'application/vnd.android.package-archive', apk]);
  if (r.code === 0) return true;
  r = await clcRun('xdg-open', [apk]);
  if (r.code === 0) return true;
  const uri = apk.startsWith('/') ? 'file://' + apk : apk;
  r = await clcRun('am', ['start', '-a', 'android.intent.action.VIEW', '-d', uri, '-t', 'application/vnd.android.package-archive']);
  return r.code === 0;
}

async function api(req: Req, res: Res, url: string): Promise<void> {
  const m = req.method || 'GET', env = detectEnv();
  const J = (o: unknown, c = 200) => send(res, c, o);
  const d = ['POST', 'PUT', 'DELETE'].includes(m) ? await readBody(req) : {};
  let r: RegExpExecArray | null;

  // ---- Sistem & Console Log ----
  if (url === '/health' || url === '/api/env') return J(env);
  if (url === '/logs') return J({ ok: true, boot: logs.bootTime, last: logs.lastId(), logs: logs.since(+(qs(req).get('since') || 0)) });
  if (url === '/logs/clear' || url === '/api/logs/clear') { logs.clear(); return J({ ok: true }); }
  if (url === '/api/logs/history') return J({ ok: true, logs: logs.since(0, Math.min(3000, +(qs(req).get('limit') || 800))) });
  if (url === '/api/logs/stream') { // SSE: Console Log real-time
    res.writeHead(200, { ...cors, 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive', 'X-Accel-Buffering': 'no' });
    const since = +(qs(req).get('since') || 0); logs.since(since, 300).forEach(x => res.write('data: ' + JSON.stringify(x) + '\n\n'));
    const off = logs.subscribe(x => res.write('data: ' + JSON.stringify(x) + '\n\n')), ping = setInterval(() => res.write(': ping\n\n'), 20000);
    req.on('close', () => { off(); clearInterval(ping); }); return;
  }

  // ---- Terminal / jobs ----
  if (url === '/exec/start') { const x = term.start({ cmd: d.cmd, cwd: d.cwd, env: d.env && typeof d.env === 'object' ? d.env : undefined, src: d.src, shell: d.shell, agent: !!d.agent, timeoutSec: +d.timeoutSec || undefined, idleSec: +d.idleSec || undefined }); return x.error ? J({ error: x.error }, 403) : J(x); }
  if (url === '/exec/poll' || url === '/exec/cancel') {
    const j = term.get(String(d.job || '')); if (!j) return J({ error: 'Job tidak ditemukan' }, 404);
    if (url === '/exec/cancel' && !j.done) { j.se += '\n[dihentikan pengguna]'; j.kill(); }
    return J(term.view(j));
  }
  if (url === '/exec/input') { const j = term.get(String(d.job || '')); if (!j || j.done) return J({ error: 'Job tidak aktif' }, 404); j.write(String(d.data ?? '')); return J({ ok: true }); }
  if (url === '/jobs') return J({ jobs: term.list() });
  if (url === '/cwd') { const t = term.changeDir(String(d.from || ROOT), String(d.to || '.'), env.home); return t ? J({ ok: true, cwd: t }) : J({ error: 'Folder tidak ada' }, 404); }
  if (url === '/exec') {
    // Cek biner dari dialog Install (Windows): ikut memeriksa WSL
    const mm = /^where\s+([\w.@+-]+)\s+>nul/.exec(String(d.cmd || ''));
    if (mm) return J({ stdout: (await probe(mm[1])) ? '__OK__\n' : '__NOBIN__\n', stderr: '', code: 0 });
    const x = await term.runOnce(String(d.cmd || ''), d.cwd); return x.error ? J({ error: x.error }, 403) : J(x); }
  if (url === '/run') {
    const M: Record<string, [string, string]> = { python: ['py', 'python3 main.py'], js: ['js', 'node main.js'], ts: ['ts', 'npx -y tsx main.ts'], bash: ['sh', 'bash main.sh'], php: ['php', 'php main.php'], ruby: ['rb', 'ruby main.rb'], perl: ['pl', 'perl main.pl'], go: ['go', 'go run main.go'] };
    const x = M[d.lang]; if (!x) return J({ error: 'Bahasa tidak didukung: ' + d.lang }, 400);
    const dir = fs.mkdtempSync(path.join(ROOT, '.ib_run-')); fs.writeFileSync(path.join(dir, 'main.' + x[0]), String(d.code || ''));
    const t0 = Date.now(), o = await term.runOnce(x[1], dir); fs.rmSync(dir, { recursive: true, force: true });
    return o.error ? J({ error: o.error }, 403) : J({ output: (o.stdout || '') + (o.stderr || ''), code: o.code, ms: Date.now() - t0 });
  }




  // ---- CatsLoveCut launcher ----
  const clcApkDownloadUrl = (process.env.CATSLOVECUT_APK_URL || '').trim() ||
    'https://github.com/oyen-arange/chatnus2/releases/download/catslovecut-apk/CatsLoveCut-0.1.1-android8-universal.apk';
  if (url === '/api/catslovecut/status' && m === 'GET') {
    const exe = clcFindExe();
    const isAndroid = process.platform === 'android';
    const installedPackage = isAndroid ? await clcAndroidInstalledPkg() : null;
    const device = isAndroid ? await clcDeviceInfo() : null;
    const apkPath = !installedPackage ? clcFindApk() : null;
    let apkSize: number | null = null;
    if (apkPath) { try { apkSize = fs.statSync(apkPath).size; } catch { /* abaikan */ } }
    return J({
      ok: true,
      platform: process.platform,
      android: isAndroid,
      androidPackage: 'com.catslovecut.editor',
      androidActivity: 'com.catslovecut.editor/.MainActivity',
      installedPackage,
      device,
      apk: apkPath,
      apkSize,
      downloadUrl: clcApkDownloadUrl,
      exe,
      launchSupported: process.platform === 'win32' || isAndroid,
      bundled: path.join(PROJECT_DIR, 'catslovecut-app', 'CatsLoveCut.exe'),
      candidates: clcCandidates(),
    });
  }
  if (url === '/api/catslovecut/launch' && m === 'POST') {
    // ---- Android/Termux: buka app terpasang, atau pasang APK yang ada di Download ----
    if (process.platform === 'android') {
      const installed = await clcAndroidInstalledPkg();
      if (installed) {
        const launched = await clcAndroidLaunch(installed);
        if (launched) {
          logs.clog('I', 'catslovecut', 'android launch ' + installed);
          return J({ ok: true, platform: 'android', stage: 'opened', package: installed });
        }
        // Paket terdeteksi tapi intent dibatasi: minta user buka dari ikon.
        return J({ ok: false, platform: 'android', code: 'launch-blocked', package: installed, error: 'CatsLoveCut terpasang, tetapi Android/termux membatasi pembukaan otomatis. Buka CatsLoveCut dari ikon di layar HP.' }, 403);
      }
      const apk = clcFindApk();
      if (apk) {
        const opened = await clcOpenInstaller(apk);
        logs.clog('I', 'catslovecut', 'android installer ' + apk + ' opened=' + opened);
        if (opened) {
          // Tunggu install selesai, lalu buka otomatis.
          const pkgAfter = await clcWaitInstalled(180000, 2500);
          if (pkgAfter) {
            const launched = await clcAndroidLaunch(pkgAfter);
            if (launched) {
              logs.clog('I', 'catslovecut', 'android auto-launch after install ' + pkgAfter);
              return J({ ok: true, platform: 'android', stage: 'opened', package: pkgAfter, installed: true, message: 'CatsLoveCut sudah terpasang dan dibuka.' });
            }
            return J({ ok: true, platform: 'android', stage: 'opened', package: pkgAfter, installed: true, message: 'CatsLoveCut sudah terpasang. Buka aplikasi CatsLoveCut dari layar HP.' });
          }
          return J({ ok: true, platform: 'android', stage: 'installer', apk, message: 'Installer APK dibuka. Ketuk "Pasang/Install", lalu tekan tombol Buka lagi.' });
        }
        return J({ ok: false, platform: 'android', code: 'installer-blocked', apk, error: 'APK ditemukan, tetapi installer tidak bisa dibuka otomatis. Buka file APK ini dari aplikasi File Manager, lalu pasang: ' + apk }, 409);
      }
      return J({
        ok: false, platform: 'android', code: 'apk-missing', stage: 'download',
        downloadUrl: clcApkDownloadUrl,
        device: await clcDeviceInfo(),
        error: 'CatsLoveCut belum terpasang dan APK belum ditemukan di HP. Unduh APK dari GitHub, pasang, lalu aplikasi akan terbuka otomatis.',
      }, 404);
    }
    if (process.platform !== 'win32') {
      return J({ ok: false, platform: process.platform, error: 'Peluncuran langsung saat ini didukung di Windows (aplikasi desktop) dan Android/Termux (APK). Di OS ini, buka CatsLoveCut secara manual.' }, 400);
    }
    const exe = clcFindExe();
    if (!exe) return J({ ok: false, error: 'CatsLoveCut.exe tidak ditemukan di komputer/server ini. Pasang CatsLoveCut dulu, atau atur variabel CATSLOVECUT_EXE ke path lengkap CatsLoveCut.exe.' }, 404);
    try {
      const child = spawn(exe, [], { cwd: path.dirname(exe), detached: true, stdio: 'ignore', windowsHide: false });
      child.on('error', (e) => logs.clog('E', 'catslovecut', 'gagal launch: ' + errMsg(e)));
      child.unref();
      logs.clog('I', 'catslovecut', 'launch ' + exe + ' pid=' + (child.pid || '?'));
      return J({ ok: true, platform: 'win32', pid: child.pid || null, exe });
    } catch (e) { return J({ ok: false, error: errMsg(e) }, 500); }
  }

  // ---- Skill Hub: GitHub realtime (skill) + registry MCP ----
  if (url === '/api/hub/config') { if (m === 'PUT' || m === 'POST') hub.setHubToken(String(d.token || '')); return J({ ok: true, ...hub.hubConfig() }); }
  if (url === '/api/hub/search') { try { const k = qs(req).get('kind') === 'mcp' ? 'mcp' : 'skill'; return J({ ok: true, repos: await hub.searchRepos(qs(req).get('q') || '', k) }); } catch (e) { return J({ error: errMsg(e) }, 502); } }
  if (url === '/api/hub/skills') { try { return J({ ok: true, ...(await hub.listSkills(String(qs(req).get('repo') || ''), qs(req).get('branch') || undefined)) }); } catch (e) { return J({ error: errMsg(e) }, 502); } }
  if (url === '/api/hub/install' && m === 'POST') { try { return J({ ok: true, ...(await hub.installSkill(String(d.repo || ''), String(d.dir || ''), d.branch, !!d.force)) }); } catch (e) { return J({ error: errMsg(e) }, 400); } }
  if (url === '/api/hub/updates') { try { return J({ ok: true, updates: await hub.checkUpdates() }); } catch (e) { return J({ error: errMsg(e) }, 502); } }
  if ((r = /^\/api\/hub\/update\/([\w-]+)$/.exec(url)) && m === 'POST') { try { return J({ ok: true, ...(await hub.updateSkill(r[1])) }); } catch (e) { return J({ error: errMsg(e) }, 400); } }
  if (url === '/api/hub/mcp/search') { try { return J({ ok: true, ...(await hub.mcpSearch(qs(req).get('q') || '', qs(req).get('cursor') || undefined)) }); } catch (e) { return J({ error: errMsg(e) }, 502); } }
  if (url === '/api/hub/mcp' && m === 'GET') return J({ ok: true, servers: hub.mcpList() });
  if (url === '/api/hub/mcp/install' && m === 'POST') { try { return J({ ok: true, key: await hub.mcpInstall(String(d.name || ''), { kind: d.kind === 'remote' ? 'remote' : 'package', index: +d.index || 0 }, d.env || {}) }); } catch (e) { return J({ error: errMsg(e) }, 400); } }
  if ((r = /^\/api\/hub\/mcp\/([\w-]+)$/.exec(url))) {
    if (m === 'DELETE') return hub.mcpRemove(r[1]) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
    if (m === 'PUT' || m === 'POST') return hub.mcpToggle(r[1], !!d.enabled) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
  }
  // ---- Token realtime & sidecar Go ----
  if (url === '/api/meter') return J({ ok: true, ...meter.snapshot(), sidecar: sidecar.status() });
  if (url === '/api/sidecar') return J({ ok: true, ...sidecar.status() });
  if (url === '/api/meter/stream') {
    res.writeHead(200, { ...cors, 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive', 'X-Accel-Buffering': 'no' });
    res.write('data: ' + JSON.stringify({ snapshot: meter.snapshot() }) + '\n\n');
    const off = meter.subscribe(e => res.write('data: ' + JSON.stringify({ live: e, totals: meter.totals }) + '\n\n')), ping = setInterval(() => res.write(': ping\n\n'), 20000);
    req.on('close', () => { off(); clearInterval(ping); }); return;
  }
  // ---- Konfigurasi agent: katalog provider, baca/tulis file konfigurasi, daftar model ----
  if (url === '/api/catalog') return J({ ok: true, providers: PROVIDERS(), agents: AGENT_MAP, generic: GENERIC_MAP });
  if (url === '/api/provider-models' && m === 'POST') { const x = await cfg.listModels(String(d.base || ''), String(d.key || ''), String(d.type || 'openai')); return 'error' in x ? J({ error: x.error }, 400) : J({ ok: true, ...x }); }
  if ((r = /^\/api\/agents\/([\w-]+)\/config$/.exec(url))) {
    if (m === 'GET') return J({ ok: true, ...cfg.read(r[1], qs(req).get('cwd') || undefined) });
    if (m === 'PUT' || m === 'POST') {
      const x = d.content != null ? cfg.writeRaw(r[1], String(d.content), d.cwd) : cfg.apply(r[1], d.form || {}, d.cwd);
      if ('error' in x) return J({ error: x.error }, 400);
      logs.clog('OK', 'config', 'Konfigurasi ' + r[1] + ' disimpan: ' + x.path);
      return J({ ...x });
    }
  }
  // ---- AI Agent: deteksi lingkungan + rencana install ----
  if (url === '/api/agents') return J({ ok: true, env, agents: await ag.status(env) });
  if ((r = /^\/api\/agents\/([\w-]+)\/install$/.exec(url)) && m === 'POST') {
    const a = ag.find(r[1]); if (!a) return J({ error: 'Agent tidak dikenal' }, 404);
    const p = await ag.plan(a, env), cmd = String(d.cmd || p.cmd).trim();
    if (!cmd) return J({ error: p.note || 'Tidak ada perintah install untuk lingkungan ini' }, 400);
    if (!p.supported && !d.force) return J({ error: p.note, plan: p }, 409);
    const x = term.start({ cmd, src: 'install:' + a.id, shell: d.shell || p.shell }); return x.error ? J({ error: x.error }, 403) : J({ ...x, cmd, plan: p });
  }

  // ---- Files workspace ----
  if (url === '/files') {
    const out: any[] = [], skip = new Set(['node_modules', '.git']);
    const walk = (dir: string, depth: number) => { if (depth > 10 || out.length >= 5000) return; let l: fs.Dirent[] = []; try { l = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
      for (const e of l) { if (skip.has(e.name) || e.name.startsWith('.ib_run-')) continue; const f = path.join(dir, e.name);
        if (e.isDirectory()) walk(f, depth + 1); else if (e.isFile()) { try { const s = fs.statSync(f); out.push({ path: path.relative(ROOT, f).split(path.sep).join('/'), size: s.size, mtime: s.mtime.toISOString() }); } catch { /* skip */ } } } };
    walk(ROOT, 0); out.sort((a, b) => (a.mtime < b.mtime ? 1 : -1)); return J({ ok: true, files: out });
  }
  if (url === '/file' && m === 'GET') {
    const rel = qs(req).get('path') || '', f = rel ? inside(ROOT, rel) : null;
    if (!f || f === ROOT || !fs.existsSync(f) || !fs.statSync(f).isFile()) return J({ error: 'File tidak ditemukan / path tidak valid' }, 404);
    const real = fs.realpathSync(f), rr = fs.realpathSync(ROOT); if (!real.startsWith(rr + path.sep)) return J({ error: 'Path tidak valid' }, 400);
    const ext = path.extname(f).slice(1).toLowerCase(), st = fs.statSync(f);
    res.writeHead(200, { ...cors, 'Content-Type': MT[ext] || 'application/octet-stream', 'Content-Length': st.size, 'Content-Disposition': "attachment; filename*=UTF-8''" + encodeURIComponent(path.basename(f)), 'Cache-Control': 'no-store' });
    return void fs.createReadStream(f).pipe(res);
  }
  if (url === '/write') {
    const f = inside(ROOT, String(d.path || '')); if (!f || f === ROOT) return J({ error: 'Path tidak valid (harus di dalam workspace)' }, 400);
    fs.mkdirSync(path.dirname(f), { recursive: true });
    const buf = d.encoding === 'base64' ? Buffer.from(String(d.content || ''), 'base64') : Buffer.from(String(d.content || ''));
    fs.writeFileSync(f, buf); return J({ ok: true, path: path.relative(ROOT, f), bytes: buf.length });
  }
  if (url === '/proxy') { // izinkan hanya API deploy tertentu (hindari CORS)
    const u = new URL(d.url), ok = ['api.github.com', 'api.vercel.com', 'api.netlify.com', 'api.cloudflare.com'];
    if (u.protocol !== 'https:' || !ok.includes(u.host)) return J({ error: 'Host tidak diizinkan: ' + u.host }, 400);
    const meth = String(d.method || 'GET').toUpperCase(), hd: Record<string, string> = { ...(d.headers || {}) }; let body = d.body;
    if (Array.isArray(d.form)) { const fd = new FormData(); for (const f of d.form) f.filename ? fd.append(f.name, new Blob([f.content], { type: f.type || 'text/plain' }), f.filename) : fd.append(f.name, String(f.content)); body = fd; delete hd['Content-Type']; delete hd['content-type']; }
    const x = await fetch(u, { method: meth, headers: hd, body: meth === 'GET' || meth === 'HEAD' ? undefined : body }); return J({ status: x.status, body: await x.text() });
  }
  if (url === '/fwd') { // proxy server TTS lokal; host dibatasi lewat TTS_HOSTS
    const u = new URL(d.url), hosts = (process.env.TTS_HOSTS || 'localhost:8788,127.0.0.1:8788').split(',');
    if (!hosts.includes(u.host)) return J({ error: 'Host tidak diizinkan: ' + u.host + ' (atur TTS_HOSTS)' }, 400);
    const x = await fetch(u, { method: d.method || 'POST', headers: d.headers || { 'Content-Type': 'application/json' }, body: d.body == null ? undefined : typeof d.body === 'string' ? d.body : JSON.stringify(d.body) });
    res.writeHead(x.status, { ...cors, 'Content-Type': x.headers.get('content-type') || 'application/octet-stream' }); return void res.end(Buffer.from(await x.arrayBuffer()));
  }

  // ---- Endpoint & Key, Combo (disimpan di backend, key tidak pernah dikirim utuh) ----
  if (url === '/nus/sync' && m === 'POST') { g.sync(d); return J({ ok: true }); }
  if (url === '/api/appkey') return J({ ok: true, key: g.appKey() });
  if (url === '/api/gateway') return J({ ok: true, ...g.view() });
  if ((r = /^\/api\/providers\/([\w.-]+)$/.exec(url))) {
    if (m === 'PUT') { const e = g.setProvider(r[1], String(d.base || ''), d.key ? String(d.key) : undefined); return e ? J({ error: e }, 400) : J({ ok: true }); }
    if (m === 'DELETE') return g.delProvider(r[1]) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
  }
  if ((r = /^\/api\/providers\/([\w.-]+)\/keys\/(\d+)$/.exec(url)) && m === 'DELETE') return g.delProviderKey(r[1], +r[2]) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
  if (url === '/api/apikeys' && m === 'POST') return J({ ok: true, key: g.newApiKey(), note: 'Simpan sekarang: key ini tidak akan ditampilkan utuh lagi.' });
  if ((r = /^\/api\/apikeys\/([0-9a-f]{8})$/.exec(url)) && m === 'DELETE') return g.delApiKey(r[1]) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
  if (url === '/api/combos' && (m === 'PUT' || m === 'POST')) { const e = g.setCombo(d); return e ? J({ error: e }, 400) : J({ ok: true }); }
  if ((r = /^\/api\/combos\/([\w.-]+)$/.exec(url)) && m === 'DELETE') return g.delCombo(r[1]) ? J({ ok: true }) : J({ error: 'Tidak ada' }, 404);
  if (url === '/api/settings' && m === 'PUT') { g.setSettings({ injectSkills: !!d.injectSkills }); return J({ ok: true }); }

  // ---- Muse AI multi-account pool (session cookie / auth token, bukan API key resmi) ----
  if (url === '/api/muse/pool' || url.startsWith('/api/muse/pool/')) {
    const rest = url === '/api/muse/pool' ? '' : url.slice('/api/muse/pool/'.length);
    const x = museApi(m, rest, d);
    return J(x.body, x.status);
  }

  // ---- Alight Motion (ChatNUS): XML preset, bitrate 5MB, AI edit, native Rust opsional ----
  if (url === '/api/alight/status') return J({ ok: true, presets: ALIGHT_PRESETS, native: alightNative.status(), combos: g.gw.data.combos.map(c => c.name) });
  if (url === '/api/alight/bitrate' && m === 'POST') return J({ ok: true, ...computeBitrate(+d.duration || 5, +d.targetSizeMB || 5, d.audioKbps === undefined ? 96 : +d.audioKbps, d.overhead === undefined ? 0.9 : +d.overhead) });
  if (url === '/api/alight/xml' && m === 'POST') {
    const project = d.project && typeof d.project === 'object' ? d.project : d;
    const preset = findPreset(String(d.preset || '5mb'));
    try {
      const built = buildAlightXml(project, preset.id);
      const native = await alightNative.tryXml(project, preset.id);
      if (native && native.xml) {
        logs.clog('OK', 'alight', 'XML preset dibuat oleh engine Rust native (' + preset.name + ', ' + built.stats.layers + ' layer)');
        return J({ ok: true, ...built, xml: native.xml, engine: 'rust', filename: native.filename || built.filename });
      }
      logs.clog('OK', 'alight', 'XML preset dibuat (' + preset.name + ', ' + built.stats.layers + ' layer)');
      return J({ ok: true, ...built, engine: 'typescript' });
    } catch (e) { return J({ error: errMsg(e) }, 400); }
  }
  if (url === '/api/alight/ai' && m === 'POST') {
    const messages = Array.isArray(d.messages) ? d.messages : [];
    if (!messages.length) return J({ error: 'messages wajib diisi' }, 400);
    try {
      const out = await g.askChat(messages, { model: d.model ? String(d.model) : undefined, maxTokens: +d.maxTokens || 2400 });
      logs.clog('OK', 'alight', 'AI editor menjawab lewat ' + out.provider + '/' + out.model);
      return J({ ok: true, ...out });
    } catch (e) { return J({ error: errMsg(e) }, 502); }
  }

  // ---- Quota Tracker & Token Saver ----
  if (url === '/nus/status') return J({ ok: true, use: q.legacy(), ts: saver.stats.data });
  if (url === '/api/quota') return J({ ok: true, providers: q.snapshot(), saver: saver.stats.data });
  if ((r = /^\/api\/quota\/limits\/([\w.:-]+)$/.exec(url)) && m === 'PUT') { q.setLimit(r[1], { reqPerDay: +d.reqPerDay || undefined, tokPerDay: +d.tokPerDay || undefined, resetHourUTC: +d.resetHourUTC || 0 }); return J({ ok: true }); }
  if (url === '/api/quota/reset' && m === 'POST') { q.reset(d.provider); return J({ ok: true }); }
  if (url === '/api/saver') { if (m === 'PUT') { g.gw.data.saver = { rtk: !!d.rtk, caveman: d.caveman || '', ponytail: !!d.ponytail, max: +d.max || 6000 }; g.gw.save(); } return J({ ok: true, saver: g.gw.data.saver, stats: saver.stats.data }); }
  if (url === '/api/saver/preview' && m === 'POST') { const x = saver.apply(d.messages, { ...g.gw.data.saver, ...(d.config || {}) }); return J({ ok: true, ...x }); }

  // ---- Skill ----
  if (url === '/api/skills' && m === 'GET') return J({ ok: true, skills: sk.list() });
  if (url === '/api/skills/prompt') return J({ ok: true, prompt: sk.prompt() });
  if (url === '/api/skills/bundle') return J({ ok: true, skills: sk.bundle() });
  if (url === '/api/skills/install' && m === 'POST') { const x = await sk.install(String(d.url || ''), d.name); return x.error ? J({ error: x.error }, 400) : J({ ok: true, name: x.name }); }
  if ((r = /^\/api\/skills\/([\w-]+)(\/(run|toggle))?$/.exec(url))) {
    const n = r[1], act = r[3];
    if (!act && m === 'GET') { const s = sk.read(n); return s ? J({ ok: true, skill: s }) : J({ error: 'Skill tidak ada' }, 404); }
    if (!act && m === 'PUT') { const e = sk.write(n, d.description, d.body, d.runner); return e ? J({ error: e }, 400) : J({ ok: true }); }
    if (!act && m === 'DELETE') return sk.remove(n) ? J({ ok: true }) : J({ error: 'Skill tidak ada' }, 404);
    if (act === 'toggle' && m === 'POST') { sk.toggle(n, !!d.enabled); return J({ ok: true }); }
    if (act === 'run' && m === 'POST') { const x: any = await sk.run(n, Array.isArray(d.args) ? d.args : [], String(d.input || '')); return x.error ? J({ error: x.error }, 400) : J({ ok: true, ...x }); }
  }
  return J({ error: 'Endpoint tidak ada' }, 404);
}

const srv = http.createServer(async (req, res) => {
  if (req.method === 'OPTIONS') { res.writeHead(204, cors); return void res.end(); }
  const url = (req.url || '/').split('?')[0];
  try {
    if (url === '/api/bootstrap') { // token hanya untuk halaman ChatNUS di komputer ini (bukan situs lain)
      const o = String(req.headers.origin || ''), same = !o || o === 'http://' + req.headers.host;
      if (!trusted(req) || !same || req.headers['sec-fetch-site'] === 'cross-site') return send(res, 403, { error: 'Hanya untuk halaman lokal' });
      return send(res, 200, { ok: true, url: 'http://' + req.headers.host, token: TOKEN });
    }

    // Unduh APK CatsLoveCut yang ditemukan server (LAN/loopback), tanpa token seperti aset publik.
    // Mendukung Range agar unduhan besar bisa dilanjutkan.
    if (url === '/catslovecut.apk' && (req.method === 'GET' || req.method === 'HEAD')) {
      const apk = clcFindApk();
      if (!apk) { res.writeHead(404, { ...cors, 'Content-Type': 'text/plain; charset=utf-8' }); return void res.end('APK CatsLoveCut tidak ditemukan di server.'); }
      const st = fs.statSync(apk);
      const base = {
        ...cors,
        'Content-Type': 'application/vnd.android.package-archive',
        'Content-Disposition': 'attachment; filename="CatsLoveCut-Android.apk"',
        'Cache-Control': 'no-store',
        'Accept-Ranges': 'bytes',
      };
      const range = /^bytes=(\d*)-(\d*)$/.exec(String(req.headers.range || ''));
      if (range) {
        let start = range[1] ? +range[1] : 0;
        let end = range[2] ? +range[2] : st.size - 1;
        if (Number.isNaN(start) || Number.isNaN(end) || start > end || start >= st.size) {
          res.writeHead(416, { ...base, 'Content-Range': 'bytes */' + st.size }); return void res.end();
        }
        end = Math.min(end, st.size - 1);
        res.writeHead(206, { ...base, 'Content-Range': `bytes ${start}-${end}/${st.size}`, 'Content-Length': end - start + 1 });
        if (req.method === 'HEAD') return void res.end();
        return void fs.createReadStream(apk, { start, end }).pipe(res);
      }
      res.writeHead(200, { ...base, 'Content-Length': st.size });
      if (req.method === 'HEAD') return void res.end();
      return void fs.createReadStream(apk).pipe(res);
    }

    // Jalur internal untuk sidecar Go: hanya dari loopback dan dengan rahasia per proses.
    if (url.startsWith('/internal/')) {
      if (!isLoopback(req.socket.remoteAddress) || !safeEq(String(req.headers['x-nus-internal'] || ''), sidecar.INTERNAL)) return send(res, 403, { error: 'Dilarang' });
      const b = await readBody(req);
      if (url === '/internal/plan') return send(res, 200, g.plan(String(b.auth || ''), b.body || {}));
      if (url === '/internal/usage') {
        const u = b || {}, p = String(u.provider || ''), k = String(u.kid || '');
        if (u.cooldownSec > 0) q.cooldown(p, k, +u.cooldownSec);
        q.record(p, String(u.model || ''), k, +u.pt || 0, +u.ct || 0, !!u.ok);
        if (u.ok) q.clearCool(p, k);
        if (!u.ok && u.status) logs.clog('W', 'go', p + '/' + u.model + ' → HTTP ' + u.status + (u.cooldownSec ? ' (key istirahat ' + u.cooldownSec + ' dtk)' : ''));
        return send(res, 200, { ok: true });
      }
      if (url === '/internal/meter') { meter.merge(Array.isArray(b.events) ? b.events : []); return send(res, 200, { ok: true }); }
      return send(res, 404, { error: 'Tidak ada' });
    }
    if (url.startsWith('/v1/')) return await g.v1(req, res, url);
    const apiish = url.startsWith('/api/') || url.startsWith('/nus/') || ['/health', '/logs', '/logs/clear', '/exec', '/exec/start', '/exec/poll', '/exec/cancel', '/exec/input', '/jobs', '/cwd', '/run', '/files', '/file', '/write', '/proxy', '/fwd'].includes(url);
    if (!apiish) return serveStatic(req, res, url);
    const tok = bearer(req) || (url === '/api/logs/stream' || url === '/api/meter/stream' ? qs(req).get('access_token') || '' : '');
    if (!safeEq(tok, TOKEN)) return send(res, 401, { error: 'Token salah atau kosong' });
    if (!['/logs', '/health', '/exec/poll', '/jobs', '/nus/status', '/api/logs/stream', '/api/meter', '/api/meter/stream', '/api/sidecar'].includes(url)) logs.clog('I', 'http', req.method + ' ' + url);
    await api(req, res, url);
  } catch (e) { send(res, 500, { error: errMsg(e) }); }
});

srv.listen(PORT, HOST, () => {
  const lan = HOST === '0.0.0.0' ? Object.values(os.networkInterfaces()).flat().find(i => i && i.family === 'IPv4' && !i.internal)?.address : null;
  console.log('ChatNUS aktif di http://' + (HOST === '0.0.0.0' ? 'localhost' : HOST) + ':' + PORT + (lan ? '  (jaringan: http://' + lan + ':' + PORT + ')' : ''));
  console.log('Workspace: ' + ROOT + ' | data: ' + DATA_DIR + ' | terminal: ' + (TERMINAL_ON ? 'aktif' : 'MATI') + ' | mode aman: ' + (SAFE_MODE ? 'ya' : 'tidak'));
  if (HOST !== '127.0.0.1' && HOST !== 'localhost') console.warn('PERINGATAN: server terbuka di jaringan. Pakai token kuat dan HTTPS (reverse proxy).');
  sidecar.start();
  initMuse(); // multi-account-museai.js: log [muse-pool] + status pool saat server mulai
  const t = detectEnv(); console.log('Lingkungan: ' + t.os + (t.wsl ? ' (WSL)' : '') + ' / ' + t.shellKind + ' / Node ' + t.node);
  // token hanya ke terminal server, jangan masuk Console Log / file log
  if (!process.env.IB_TOKEN) process.stdout.write('Token (untuk akses jarak jauh): ' + TOKEN + '\n');
});
for (const s of ['SIGINT', 'SIGTERM'] as const) process.on(s, () => { sidecar.stop(); flushAll(); process.exit(0); });
process.on('uncaughtException', e => console.error('uncaught: ' + errMsg(e)));
process.on('unhandledRejection', e => console.error('unhandled: ' + errMsg(e)));
