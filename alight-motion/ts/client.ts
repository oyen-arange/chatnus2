/**
 * Alight Motion (ChatNUS) — klien TypeScript untuk backend `/api/alight/*`.
 *
 * Tanpa dependensi; bisa dipakai di browser (frontend editor sudah memakai fetch sendiri),
 * Node 18+, atau aplikasi TS lain yang ingin memakai mesin AI edit + pembangun XML preset.
 *
 *   const alight = new AlightClient({ baseUrl: 'http://localhost:8787', token: '<IB_TOKEN>' });
 *   const st = await alight.status();
 *   const xml = await alight.buildXml(project, '5mb');
 *   const plan = await alight.aiEdit([{ role: 'user', content: 'Buat sinematik dan tambah judul' }]);
 */

export type AlightLayerType = 'video' | 'image' | 'audio' | 'text' | 'shape';

export interface AlightLayer {
  id: string;
  type: AlightLayerType;
  name?: string;
  start: number;
  end: number;
  x?: number;
  y?: number;
  scale?: number;
  rotation?: number;
  opacity?: number;
  hidden?: boolean;
  blend?: string;
  anim?: string;
  animDur?: number;
  text?: string;
  fontSize?: number;
  color?: string;
  fontWeight?: string;
  align?: 'left' | 'center' | 'right';
  stroke?: string;
  strokeWidth?: number;
  fill?: string;
  shape?: 'rect' | 'ellipse' | 'circle' | 'triangle' | 'star' | 'line';
  w?: number;
  h?: number;
  radius?: number;
  speed?: number;
  volume?: number;
  trimStart?: number;
  keyframes?: Record<string, unknown>;
  effects?: Record<string, unknown>;
  [key: string]: unknown;
}

export interface AlightEffect {
  id?: string;
  type: string;
  start: number;
  end: number;
  intensity?: number;
}

export interface AlightProject {
  name?: string;
  width: number;
  height: number;
  fps: number;
  duration: number;
  background?: string;
  layers: AlightLayer[];
  effects?: AlightEffect[];
}

export interface AlightPresetInfo {
  id: string;
  name: string;
  description: string;
  targetSizeMB: number;
  fps: number;
  scale: number;
  container: string;
  aspect?: string;
}

export interface AlightNativeInfo {
  available: boolean;
  binary?: string;
  crate?: string;
  dir?: string;
}

export interface AlightStatus {
  ok: true;
  presets: AlightPresetInfo[];
  native: AlightNativeInfo;
  combos: string[];
}

export interface AlightBitrate {
  targetSizeMB: number;
  targetBytes: number;
  durationSec: number;
  totalKbps: number;
  videoKbps: number;
  videoBps: number;
  audioKbps: number;
  overhead: number;
}

export interface AlightXmlStats {
  width: number;
  height: number;
  fps: number;
  duration: number;
  layers: number;
  keyframes: number;
  effects: number;
  preset: string;
  videoBitrateKbps: number;
  targetBytes: number;
}

export interface AlightXmlResult {
  ok: true;
  xml: string;
  filename: string;
  preset: AlightPresetInfo;
  bitrate: AlightBitrate;
  stats: AlightXmlStats;
  engine: 'rust' | 'typescript' | string;
}

export interface AlightChatMessage {
  role: 'system' | 'user' | 'assistant';
  content: string;
}

export interface AlightAiResult {
  ok: true;
  text: string;
  model?: string;
  provider?: string;
}

export interface AlightClientOptions {
  /** Alamat server ChatNUS, mis. http://localhost:8787 (bawaan: origin browser). */
  baseUrl?: string;
  /** Token admin ChatNUS (IB_TOKEN); dikirim sebagai Authorization: Bearer. */
  token?: string;
  /** Implementasi fetch kustom (untuk pengujian / runtime lain). */
  fetchImpl?: FetchLike;
}

export interface FetchInit {
  method?: string;
  headers?: Record<string, string>;
  body?: string;
  signal?: AbortSignal;
}

export interface FetchResponse {
  ok: boolean;
  status: number;
  json(): Promise<unknown>;
  text?(): Promise<string>;
}

export type FetchLike = (url: string, init?: FetchInit) => Promise<FetchResponse>;

export class AlightApiError extends Error {
  status: number;
  details: unknown;
  constructor(message: string, status: number, details?: unknown) {
    super(message);
    this.name = 'AlightApiError';
    this.status = status;
    this.details = details;
  }
}

function defaultFetch(): FetchLike {
  const g = globalThis as unknown as { fetch?: FetchLike };
  if (!g.fetch) throw new AlightApiError('fetch tidak tersedia di runtime ini; kirim fetchImpl', 0);
  return g.fetch.bind(globalThis);
}

export class AlightClient {
  readonly baseUrl: string;
  readonly token: string;
  private readonly fetchImpl: FetchLike;

  constructor(opts: AlightClientOptions = {}) {
    const base = opts.baseUrl !== undefined ? opts.baseUrl : (typeof location !== 'undefined' ? location.origin : 'http://localhost:8787');
    this.baseUrl = String(base).replace(/\/+$/, '');
    this.token = opts.token || '';
    this.fetchImpl = opts.fetchImpl || defaultFetch();
  }

  /** Panggil endpoint /api/alight/* dan kembalikan JSON; melempar AlightApiError bila gagal. */
  async request<T>(path: string, init: FetchInit = {}): Promise<T> {
    const headers: Record<string, string> = { ...(init.headers || {}) };
    if (this.token) headers.Authorization = 'Bearer ' + this.token;
    if (init.body !== undefined) headers['Content-Type'] = 'application/json';
    let res: FetchResponse;
    try {
      res = await this.fetchImpl(this.baseUrl + path, { ...init, headers });
    } catch (e) {
      throw new AlightApiError('Tidak dapat menghubungi server ChatNUS: ' + (e instanceof Error ? e.message : String(e)), 0);
    }
    let data: unknown = null;
    try { data = await res.json(); } catch { /* bukan JSON */ }
    if (!res.ok) {
      const msg = data && typeof data === 'object' && 'error' in data ? String((data as { error?: unknown }).error) : 'HTTP ' + res.status;
      throw new AlightApiError(msg, res.status, data);
    }
    return data as T;
  }

  /** GET /api/alight/status — daftar preset, status engine Rust native, dan combo yang tersedia. */
  status(): Promise<AlightStatus> {
    return this.request<AlightStatus>('/api/alight/status');
  }

  /** POST /api/alight/bitrate — hitung bitrate agar hasil mendekati target ukuran (mis. 5MB). */
  bitrate(durationSec: number, targetSizeMB = 5, audioKbps = 96, overhead = 0.9): Promise<AlightBitrate & { ok: true }> {
    return this.request('/api/alight/bitrate', {
      method: 'POST',
      body: JSON.stringify({ duration: durationSec, targetSizeMB, audioKbps, overhead })
    });
  }

  /** POST /api/alight/xml — bangun XML proyek (engine Rust native bila sudah dibangun, selain itu TypeScript). */
  buildXml(project: AlightProject, preset: string = '5mb'): Promise<AlightXmlResult> {
    return this.request<AlightXmlResult>('/api/alight/xml', {
      method: 'POST',
      body: JSON.stringify({ project, preset })
    });
  }

  /** POST /api/alight/ai — minta combo ChatNUS menyusun rencana edit (JSON ops) dari pesan. */
  aiEdit(messages: AlightChatMessage[], opts: { model?: string; maxTokens?: number; signal?: AbortSignal } = {}): Promise<AlightAiResult> {
    const body: Record<string, unknown> = { messages, maxTokens: opts.maxTokens || 1800 };
    if (opts.model) body.model = opts.model;
    return this.request<AlightAiResult>('/api/alight/ai', {
      method: 'POST',
      body: JSON.stringify(body),
      signal: opts.signal
    });
  }
}
