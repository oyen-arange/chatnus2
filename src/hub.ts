import fs from 'node:fs';
import path from 'node:path';
import { SKILLS_DIR, ROOT } from './config';
import { open } from './store';
import { clog } from './logs';
import { mask, errMsg } from './util';
import * as skills from './skills';

const API = (process.env.GITHUB_API || 'https://api.github.com').replace(/\/+$/, '');
const RAW = (process.env.GITHUB_RAW || 'https://raw.githubusercontent.com').replace(/\/+$/, '');
const REG = (process.env.MCP_REGISTRY || 'https://registry.modelcontextprotocol.io/v0.1').replace(/\/+$/, '');
const UA = { 'User-Agent': 'ChatNUS-Hub', Accept: 'application/vnd.github+json' };
const hcfg = open('hub.json', { token: '' });
const auth = (): Record<string, string> => { const t = process.env.GITHUB_TOKEN || hcfg.data.token; return t ? { Authorization: 'Bearer ' + t } : {}; };
export const hubConfig = () => ({ hasToken: !!(process.env.GITHUB_TOKEN || hcfg.data.token), source: process.env.GITHUB_TOKEN ? 'env' : hcfg.data.token ? 'app' : '' });
export function setHubToken(t: string): void { hcfg.data.token = String(t || '').trim().slice(0, 200); hcfg.save(); cache.clear(); }
const cache = new Map<string, { t: number; v: any }>();
const REPO = /^[\w.-]{1,100}\/[\w.-]{1,100}$/;

async function gh(p: string, ttl = 300000): Promise<any> {
  const hit = cache.get(p);
  if (hit && Date.now() - hit.t < ttl) return hit.v; // hemat kuota API GitHub (60/jam tanpa token)
  let r: Response;
  try { r = await fetch(API + p, { headers: { ...UA, ...auth() }, signal: AbortSignal.timeout(20000) }); }
  catch (e) { throw new Error('Tidak bisa menjangkau GitHub (' + errMsg(e) + '). Periksa internet / DNS / VPN.'); }
  if (r.status === 403 || r.status === 429) {
    const left = r.headers.get('x-ratelimit-remaining'), reset = Number(r.headers.get('x-ratelimit-reset')) * 1000;
    const when = reset ? ' Coba lagi sekitar ' + new Date(reset).toLocaleTimeString('id-ID') + '.' : '';
    throw new Error(left === '0' || r.status === 429 ? 'Batas API GitHub tercapai.' + when + ' Isi Token GitHub (tombol di Skill Hub) untuk batas jauh lebih longgar.' : 'GitHub menolak permintaan (403).');
  }
  if (r.status === 404) throw new Error('Repo / path tidak ditemukan di GitHub');
  if (!r.ok) throw new Error('GitHub HTTP ' + r.status);
  const j = await r.json();
  cache.set(p, { t: Date.now(), v: j });
  if (cache.size > 300) cache.delete(cache.keys().next().value as string);
  return j;
}
const mapRepo = (x: any) => ({ repo: x.full_name, description: x.description || '', stars: x.stargazers_count || 0, url: x.html_url, pushed: x.pushed_at, branch: x.default_branch, topics: x.topics || [], license: x.license?.spdx_id || '' });

/** Cari repo di GitHub secara langsung (topik skill / MCP), atau terima owner/repo & URL GitHub. */
export async function searchRepos(q: string, kind: 'skill' | 'mcp') {
  q = String(q || '').trim();
  const d = /^(?:https?:\/\/github\.com\/)?([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?$/.exec(q);
  if (d && !/\s/.test(q)) { try { return [mapRepo(await gh('/repos/' + d[1] + '/' + d[2]))]; } catch { /* lanjut ke pencarian */ } }
  const topics = kind === 'mcp' ? ['mcp-server'] : ['agent-skills', 'claude-skills'];
  const res = await Promise.allSettled(topics.map(t => gh('/search/repositories?q=' + encodeURIComponent((q ? q + ' ' : '') + 'topic:' + t) + '&sort=stars&order=desc&per_page=15')));
  const seen = new Map<string, ReturnType<typeof mapRepo>>();
  let err = '';
  for (const r of res) { if (r.status === 'fulfilled') for (const it of r.value.items || []) seen.set(it.full_name, mapRepo(it)); else err = errMsg(r.reason); }
  if (!seen.size && err) throw new Error(err);
  return [...seen.values()].sort((a, b) => b.stars - a.stars).slice(0, 25);
}

async function tree(repo: string, branch?: string) {
  if (!REPO.test(repo)) throw new Error('Format repo harus owner/nama');
  const b = branch || (await gh('/repos/' + repo)).default_branch;
  const t = await gh('/repos/' + repo + '/git/trees/' + encodeURIComponent(b) + '?recursive=1');
  return { branch: b as string, entries: (t.tree || []) as { path: string; type: string; sha: string; size?: number }[], truncated: !!t.truncated };
}

/** Semua SKILL.md di dalam repo. */
export async function listSkills(repo: string, branch?: string) {
  const t = await tree(repo, branch);
  const found = t.entries.filter(e => e.type === 'blob' && /(^|\/)SKILL\.md$/i.test(e.path)).slice(0, 150).map(e => {
    const dir = e.path.replace(/\/?SKILL\.md$/i, '');
    return { dir, name: path.basename(dir) || repo.split('/')[1], sha: e.sha, installed: fs.existsSync(path.join(SKILLS_DIR, skills.safeName(path.basename(dir) || repo.split('/')[1]), 'SKILL.md')) };
  });
  return { branch: t.branch, truncated: t.truncated, skills: found };
}

const SRC = '.nus-source.json';
const readSrc = (d: string): any => { try { return JSON.parse(fs.readFileSync(path.join(d, SRC), 'utf8')); } catch { return null; } };

/** Pasang skill dari GitHub: unduh SKILL.md + berkas pendamping (batas ukuran), catat sumbernya untuk pembaruan. */
export async function installSkill(repo: string, dir: string, branch?: string, force = false) {
  if (dir.length > 300 || /[\x00-\x1f\\]/.test(dir) || dir.split('/').includes('..') || dir.startsWith('/')) throw new Error('Path skill tidak valid');
  const t = await tree(repo, branch), pre = dir ? dir.replace(/\/+$/, '') + '/' : '';
  const skillMd = t.entries.find(e => e.type === 'blob' && e.path.toLowerCase() === (pre + 'skill.md'));
  if (!skillMd) throw new Error('SKILL.md tidak ada di ' + (dir || 'root repo'));
  let files = t.entries.filter(e => e.type === 'blob' && e.path.startsWith(pre) && !e.path.split('/').includes('..') && !/(^|\/)(\.git|node_modules)(\/|$)/.test(e.path) && (e.size || 0) <= 300000);
  if (!dir) files = files.filter(e => e.path.split('/').length <= 3);
  files = [skillMd, ...files.filter(e => e !== skillMd)].slice(0, 40); // SKILL.md selalu ikut
  if (files.reduce((n, e) => n + (e.size || 0), 0) > 2e6) throw new Error('Skill terlalu besar (>2 MB)');
  const raw = async (p: string): Promise<Buffer> => {
    let r: Response;
    try { r = await fetch(RAW + '/' + repo + '/' + encodeURIComponent(t.branch) + '/' + p.split('/').map(encodeURIComponent).join('/'), { headers: { 'User-Agent': 'ChatNUS-Hub' }, signal: AbortSignal.timeout(20000) }); }
    catch (e) { throw new Error('Tidak bisa mengunduh dari raw.githubusercontent.com (' + errMsg(e) + ')'); }
    if (!r.ok) throw new Error('Gagal mengunduh ' + p + ' (HTTP ' + r.status + ')');
    return Buffer.from(await r.arrayBuffer());
  };
  const md = (await raw(skillMd.path)).toString('utf8');
  const fm = /^---\r?\n([\s\S]*?)\r?\n---/.exec(md), nm = fm && /^name\s*:\s*["']?([^"'\r\n]+)/m.exec(fm[1]);
  const name = skills.safeName((nm && nm[1].trim()) || path.basename(dir) || repo.split('/')[1]);
  if (!skills.validName(name)) throw new Error('Nama skill tidak valid: ' + name);
  const target = path.join(SKILLS_DIR, name), old = readSrc(target);
  if (fs.existsSync(target) && !force && !(old && old.repo === repo && old.dir === dir)) throw new Error('Sudah ada skill lokal bernama "' + name + '". Hapus dulu atau pakai nama lain.');
  fs.mkdirSync(target, { recursive: true });
  const scripts: string[] = [];
  for (const e of files) {
    const rel = e.path.slice(pre.length);
    const dest = path.resolve(target, rel);
    if (dest !== target && !dest.startsWith(target + path.sep)) continue; // anti path traversal
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    fs.writeFileSync(dest, e.path === skillMd.path ? Buffer.from(md) : await raw(e.path));
    if (/\.(js|mjs|py|sh|ps1|cmd|bat|exe)$/i.test(rel)) scripts.push(rel);
  }
  if (path.basename(skillMd.path) !== 'SKILL.md') fs.renameSync(path.join(target, path.basename(skillMd.path)), path.join(target, 'SKILL.md'));
  fs.writeFileSync(path.join(target, SRC), JSON.stringify({ repo, dir, branch: t.branch, sha: skillMd.sha, installedAt: new Date().toISOString() }, null, 2));
  clog('OK', 'hub', 'Skill terpasang dari GitHub: ' + name + ' (' + repo + ')' + (scripts.length ? ' · berisi skrip: ' + scripts.join(', ') : ''));
  return { name, files: files.length, scripts, sha: skillMd.sha };
}

/** Cek pembaruan realtime: bandingkan SHA SKILL.md terpasang dengan GitHub. */
export async function checkUpdates() {
  const out: { name: string; repo: string; update: boolean; error?: string }[] = [], byRepo = new Map<string, { name: string; dir: string; sha: string; branch: string }[]>();
  for (const s of skills.list()) { const src = readSrc(path.join(SKILLS_DIR, s.name)); if (src) byRepo.set(src.repo, [...(byRepo.get(src.repo) || []), { name: s.name, dir: src.dir, sha: src.sha, branch: src.branch }]); }
  for (const [repo, arr] of byRepo) {
    try {
      const t = await tree(repo, arr[0].branch);
      for (const a of arr) { const e = t.entries.find(x => x.path.toLowerCase() === ((a.dir ? a.dir + '/' : '') + 'skill.md')); out.push({ name: a.name, repo, update: !!e && e.sha !== a.sha }); }
    } catch (e) { for (const a of arr) out.push({ name: a.name, repo, update: false, error: errMsg(e) }); }
  }
  return out;
}
export const sourceOf = (name: string): any => readSrc(path.join(SKILLS_DIR, name));
export async function updateSkill(name: string) {
  const s = sourceOf(name); if (!s) throw new Error('Skill ini bukan dari GitHub');
  return installSkill(s.repo, s.dir, s.branch, true);
}

// ================= MCP (registry resmi + penerapan ke konfigurasi agent) =================
export interface McpServer { name: string; kind: 'local' | 'remote'; command?: string; args?: string[]; url?: string; headers?: Record<string, string>; env: Record<string, string>; enabled: boolean; repo?: string; version?: string }
const store = open('mcp.json', { servers: {} as Record<string, McpServer>, applied: [] as string[] });
const win = process.platform === 'win32';

export async function mcpSearch(q: string, cursor?: string) {
  const r = await fetch(REG + '/servers?limit=20' + (q ? '&search=' + encodeURIComponent(q) : '') + (cursor ? '&cursor=' + encodeURIComponent(cursor) : ''), { headers: { 'User-Agent': 'ChatNUS-Hub' }, signal: AbortSignal.timeout(20000) });
  if (!r.ok) throw new Error('Registry MCP HTTP ' + r.status);
  const j: any = await r.json(), seen = new Set<string>();
  const servers = (j.servers || []).map((x: any) => x.server || x).filter((s: any) => s && s.name && !seen.has(s.name) && seen.add(s.name)).map((s: any) => ({
    name: s.name, title: s.title || '', description: s.description || '', version: s.version || '', repo: s.repository?.url || '',
    packages: (s.packages || []).map((p: any) => ({ type: p.registryType, id: p.identifier, version: p.version || '', transport: p.transport?.type || 'stdio',
      env: (p.environmentVariables || []).map((e: any) => ({ name: e.name, desc: e.description || '', required: !!e.isRequired, secret: !!e.isSecret, def: e.default || '' })) })),
    remotes: (s.remotes || []).map((x: any) => ({ type: x.type, url: x.url, headers: (x.headers || []).map((h: any) => ({ name: h.name, desc: h.description || '', required: !!h.isRequired, secret: !!h.isSecret })) })),
    installed: !!store.data.servers[mcpKey(s.name)]
  }));
  return { servers, next: j.metadata?.nextCursor || '' };
}
const mcpKey = (n: string): string => String(n).split('/').pop()!.toLowerCase().replace(/[^a-z0-9_-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'mcp';

export async function mcpInstall(name: string, pick: { kind: 'package' | 'remote'; index: number }, env: Record<string, string>) {
  const r = await mcpSearch(name), s = r.servers.find((x: any) => x.name === name);
  if (!s) throw new Error('Server tidak ditemukan di registry: ' + name);
  const key = mcpKey(name), safeEnv: Record<string, string> = {};
  const okKey = pick.kind === 'remote' ? /^[A-Za-z0-9_-]{1,60}$/ : /^[A-Za-z_][A-Za-z0-9_]*$/;
  for (const [k, v] of Object.entries(env || {})) if (okKey.test(k) && String(v) !== '') safeEnv[k] = String(v);
  let m: McpServer;
  if (pick.kind === 'remote') {
    const rm = s.remotes[pick.index]; if (!rm) throw new Error('Remote tidak ada');
    m = { name: key, kind: 'remote', url: rm.url, env: {}, headers: Object.fromEntries(Object.entries(safeEnv)), enabled: true, repo: s.repo, version: s.version };
  } else {
    const p = s.packages[pick.index]; if (!p) throw new Error('Paket tidak ada');
    for (const e of p.env) if (e.required && !safeEnv[e.name] && !e.def) throw new Error('Variabel wajib belum diisi: ' + e.name);
    let cmd: string, args: string[];
    if (p.type === 'npm') { cmd = 'npx'; args = ['-y', p.id + (p.version ? '@' + p.version : '')]; }
    else if (p.type === 'pypi') { cmd = 'uvx'; args = [p.id + (p.version ? '==' + p.version : '')]; }
    else if (p.type === 'oci') { cmd = 'docker'; args = ['run', '-i', '--rm', ...Object.keys(safeEnv).flatMap(k => ['-e', k]), p.id]; }
    else throw new Error('Jenis paket belum didukung: ' + p.type);
    if (win && p.type !== 'oci') { args = ['/c', cmd, ...args]; cmd = 'cmd'; } // npx/uvx di Windows butuh cmd /c
    m = { name: key, kind: 'local', command: cmd, args, env: safeEnv, enabled: true, repo: s.repo, version: p.version || s.version };
  }
  store.data.servers[key] = m; store.save(); applyMcp();
  clog('OK', 'hub', 'MCP dipasang: ' + key + ' (' + name + ')');
  return key;
}
export const mcpList = () => Object.values(store.data.servers).map(m => ({ ...m, env: Object.fromEntries(Object.entries(m.env).map(([k, v]) => [k, mask(v)])), headers: m.headers ? Object.fromEntries(Object.entries(m.headers).map(([k, v]) => [k, mask(v)])) : undefined }));
export function mcpToggle(key: string, on: boolean): boolean { const m = store.data.servers[key]; if (!m) return false; m.enabled = on; store.save(); applyMcp(); return true; }
export function mcpRemove(key: string): boolean { if (!store.data.servers[key]) return false; delete store.data.servers[key]; store.save(); applyMcp(); return true; }

const readJson = (f: string): any => { try { return JSON.parse(fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '')); } catch { return null; } };
function writeJson(f: string, o: unknown): void { try { if (fs.existsSync(f)) fs.copyFileSync(f, f + '.nus-bak'); } catch { /* ok */ } fs.writeFileSync(f, JSON.stringify(o, null, 2) + '\n'); }

/** Terapkan MCP aktif ke opencode.json (mcp) dan .mcp.json (mcpServers) di workspace; yang dilepas dihapus. */
export function applyMcp(cwd?: string): string[] {
  const dir = cwd && fs.existsSync(cwd) ? cwd : ROOT, on = Object.values(store.data.servers).filter(m => m.enabled), touched: string[] = [];
  const prev = store.data.applied;
  const oc = path.join(dir, 'opencode.json'), cl = path.join(dir, '.mcp.json');
  if (fs.existsSync(oc) || on.length) {
    const o = readJson(oc) ?? (fs.existsSync(oc) ? undefined : {});
    if (o !== undefined && o !== null) { // jangan timpa file yang tidak valid
      o.mcp = o.mcp || {}; for (const n of prev) delete o.mcp[n];
      for (const m of on) o.mcp[m.name] = m.kind === 'remote' ? { type: 'remote', url: m.url, enabled: true, ...(m.headers && Object.keys(m.headers).length ? { headers: m.headers } : {}) }
        : { type: 'local', command: [m.command, ...(m.args || [])], enabled: true, ...(Object.keys(m.env).length ? { environment: m.env } : {}) };
      if (!Object.keys(o.mcp).length) delete o.mcp;
      writeJson(oc, o); touched.push(oc);
    }
  }
  if (fs.existsSync(cl) || on.length) {
    const o = readJson(cl) ?? (fs.existsSync(cl) ? undefined : {});
    if (o !== undefined && o !== null) {
      o.mcpServers = o.mcpServers || {}; for (const n of prev) delete o.mcpServers[n];
      for (const m of on) o.mcpServers[m.name] = m.kind === 'remote' ? { type: 'http', url: m.url, ...(m.headers && Object.keys(m.headers).length ? { headers: m.headers } : {}) } : { command: m.command, args: m.args || [], ...(Object.keys(m.env).length ? { env: m.env } : {}) };
      writeJson(cl, o); touched.push(cl);
    }
  }
  store.data.applied = on.map(m => m.name); store.save();
  return touched;
}
