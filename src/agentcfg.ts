import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { ROOT } from './config';
import { AGENT_MAP } from './catalog';
import { errMsg } from './util';

export interface Form { id: string; name?: string; base: string; type?: 'openai' | 'anthropic'; model?: string; envVar?: string; apiKey?: string }
const modeOf = (id: string) => (AGENT_MAP[id] ? AGENT_MAP[id].mode : 'env');
const workdir = (c?: string): string => { try { if (c) { const r = path.resolve(c); if (fs.statSync(r).isDirectory()) return r; } } catch { /* pakai ROOT */ } return ROOT; };
export const hermesHome = (): string =>
  process.env.HERMES_HOME || (process.platform === 'win32' ? path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local'), 'hermes') : path.join(os.homedir(), '.hermes'));

function filePath(id: string, cwd?: string): { path: string; format: 'json' | 'yaml' } | null {
  if (id === 'opencode') return { path: path.join(workdir(cwd), 'opencode.json'), format: 'json' };
  if (id === 'hermes') return { path: path.join(hermesHome(), 'config.yaml'), format: 'yaml' };
  return null;
}
const stripComments = (s: string): string => { // JSONC -> JSON (hanya untuk validasi)
  let o = '', i = 0, q = false;
  while (i < s.length) {
    const c = s[i], n = s[i + 1];
    if (q) { o += c; if (c === '\\') { o += n ?? ''; i += 2; continue; } if (c === '"') q = false; i++; continue; }
    if (c === '"') { q = true; o += c; i++; continue; }
    if (c === '/' && n === '/') { while (i < s.length && s[i] !== '\n') i++; continue; }
    if (c === '/' && n === '*') { i += 2; while (i < s.length && !(s[i] === '*' && s[i + 1] === '/')) i++; i += 2; continue; }
    o += c; i++;
  }
  return o.replace(/,(\s*[}\]])/g, '$1');
};

export function read(id: string, cwd?: string) {
  const f = filePath(id, cwd);
  if (!f) return { mode: 'env' as const };
  let content = '', exists = false;
  try { content = fs.readFileSync(f.path, 'utf8').replace(/^\uFEFF/, ''); exists = true; } catch { /* belum ada */ }
  return { mode: 'file' as const, path: f.path, format: f.format, exists, content, home: id === 'hermes' ? fs.existsSync(hermesHome()) : true };
}

const backup = (p: string): void => { try { if (fs.existsSync(p)) fs.copyFileSync(p, p + '.nus-bak'); } catch { /* abaikan */ } };

/** Simpan isi file mentah (editor JSON/YAML). */
export function writeRaw(id: string, content: string, cwd?: string): { ok: true; path: string } | { error: string } {
  const f = filePath(id, cwd);
  if (!f) return { error: 'Agent ini memakai variabel lingkungan, bukan file konfigurasi.' };
  if (f.format === 'json') { try { JSON.parse(stripComments(content || '{}')); } catch (e) { return { error: 'JSON tidak valid: ' + errMsg(e) }; } }
  if (id === 'hermes' && !fs.existsSync(hermesHome())) return { error: 'Hermes belum terpasang (folder ' + hermesHome() + ' tidak ada). Install dulu.' };
  try { fs.mkdirSync(path.dirname(f.path), { recursive: true }); backup(f.path); fs.writeFileSync(f.path, content, 'utf8'); return { ok: true, path: f.path }; }
  catch (e) { return { error: 'Gagal menulis: ' + errMsg(e) }; }
}

// ---- YAML minimal: set nilai skalar pada path bersarang tanpa merusak bagian lain ----
const yq = (v: string): string => JSON.stringify(v); // string ber-kutip ganda valid di YAML
const isSkip = (l: string): boolean => /^\s*(#.*)?$/.test(l);
const indentOf = (l: string): number => (/^( *)/.exec(l) as RegExpExecArray)[1].length;
export function yamlSet(text: string, keys: string[], value: string): string {
  const lines = text.replace(/\r\n/g, '\n').split('\n');
  while (lines.length && lines[lines.length - 1].trim() === '') lines.pop();
  let lo = 0, hi = lines.length, ind = 0;
  const build = (from: number, pad: number): string[] => keys.slice(from).map((k, i, a) => ' '.repeat(pad + i * 2) + k + ':' + (i === a.length - 1 ? ' ' + yq(value) : ''));
  for (let d = 0; d < keys.length; d++) {
    const k = keys[d], last = d === keys.length - 1, re = new RegExp('^' + ' '.repeat(ind) + k.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + ':(.*)$');
    let at = -1;
    for (let i = lo; i < hi; i++) { if (!isSkip(lines[i]) && indentOf(lines[i]) === ind && re.test(lines[i])) { at = i; break; } }
    if (at < 0) { lines.splice(hi, 0, ...build(d, ind)); return lines.join('\n') + '\n'; }
    if (last) { lines[at] = ' '.repeat(ind) + k + ': ' + yq(value); return lines.join('\n') + '\n'; }
    const inline = (re.exec(lines[at]) as RegExpExecArray)[1].replace(/#.*$/, '').trim();
    if (inline) lines[at] = ' '.repeat(ind) + k + ':'; // mis. `model: ""` diubah jadi mapping
    let end = at + 1, cind = ind + 2, got = false;
    for (; end < lines.length; end++) {
      if (isSkip(lines[end])) continue;
      const li = indentOf(lines[end]);
      if (li <= ind) break;
      if (!got) { cind = li; got = true; }
    }
    while (end > at + 1 && isSkip(lines[end - 1])) end--; // jangan telan baris kosong di ujung blok
    lo = at + 1; hi = end; ind = cind;
  }
  return lines.join('\n') + '\n';
}

/** Terapkan isian (provider/base URL/model/key) ke file konfigurasi agent. */
export function apply(id: string, form: Form, cwd?: string): { ok: true; path: string; content: string } | { error: string } {
  const f = filePath(id, cwd);
  if (!f) return { error: 'Agent ini memakai variabel lingkungan.' };
  const pid = String(form.id || '').toLowerCase().replace(/[^a-z0-9_-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40);
  if (!pid) return { error: 'ID provider kosong' };
  if (!/^https?:\/\//i.test(form.base || '')) return { error: 'Base URL harus diawali http:// atau https://' };
  const base = form.base.replace(/\/+$/, ''), type = form.type === 'anthropic' ? 'anthropic' : 'openai';
  let cur = '';
  try { cur = fs.readFileSync(f.path, 'utf8').replace(/^\uFEFF/, ''); } catch { /* baru */ }
  let out: string;
  if (id === 'opencode') {
    let cfg: any = {};
    if (cur.trim()) { try { cfg = JSON.parse(stripComments(cur)); } catch (e) { return { error: 'opencode.json yang ada tidak valid (' + errMsg(e) + '). Perbaiki di tab JSON dulu.' }; } }
    cfg.$schema = cfg.$schema || 'https://opencode.ai/config.json';
    cfg.provider = cfg.provider || {};
    const prev = cfg.provider[pid] || {};
    cfg.provider[pid] = { ...prev, npm: type === 'anthropic' ? '@ai-sdk/anthropic' : '@ai-sdk/openai-compatible', name: form.name || pid,
      options: { ...(prev.options || {}), baseURL: base, ...(form.envVar ? { apiKey: '{env:' + form.envVar + '}' } : {}) },
      models: { ...(prev.models || {}), ...(form.model ? { [form.model]: { name: form.model } } : {}) } };
    if (form.model) cfg.model = pid + '/' + form.model;
    out = JSON.stringify(cfg, null, 2) + '\n';
  } else {
    if (!fs.existsSync(hermesHome())) return { error: 'Hermes belum terpasang (folder ' + hermesHome() + ' tidak ada). Install dulu.' };
    out = cur;
    out = yamlSet(out, ['providers', pid, 'api'], base);
    if (form.apiKey) out = yamlSet(out, ['providers', pid, 'api_key'], form.apiKey);
    out = yamlSet(out, ['model', 'provider'], pid);
    if (form.model) out = yamlSet(out, ['model', 'default'], form.model);
    out = yamlSet(out, ['model', 'base_url'], '');
    out = yamlSet(out, ['model', 'api_mode'], type === 'anthropic' ? 'anthropic_messages' : 'chat_completions');
  }
  try { fs.mkdirSync(path.dirname(f.path), { recursive: true }); backup(f.path); fs.writeFileSync(f.path, out, 'utf8'); return { ok: true, path: f.path, content: out }; }
  catch (e) { return { error: 'Gagal menulis: ' + errMsg(e) }; }
}

/** Ambil daftar model dari provider (di sisi server, bebas CORS). */
export async function listModels(base: string, key: string, type: string): Promise<{ models: string[] } | { error: string }> {
  if (!/^https?:\/\//i.test(base || '')) return { error: 'Base URL tidak valid' };
  try {
    const h: Record<string, string> = type === 'anthropic' ? { 'x-api-key': key, 'anthropic-version': '2023-06-01' } : key && key !== 'local' ? { Authorization: 'Bearer ' + key } : {};
    const r = await fetch(base.replace(/\/+$/, '') + '/models', { headers: h, signal: AbortSignal.timeout(15000) });
    if (!r.ok) return { error: 'HTTP ' + r.status + ' ' + (await r.text()).slice(0, 140) };
    const j: any = await r.json(), arr: any[] = Array.isArray(j) ? j : j.data || j.models || [];
    const ids = arr.map(x => String(typeof x === 'string' ? x : x.id || x.name || '').replace(/^models\//, '')).filter(Boolean);
    return { models: [...new Set(ids)].sort().slice(0, 500) };
  } catch (e) { return { error: errMsg(e) }; }
}
