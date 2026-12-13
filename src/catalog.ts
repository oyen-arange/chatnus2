import { PORT } from './config';

export interface Prov { id: string; name: string; env: string; base: string; type: 'openai' | 'anthropic'; local?: boolean; hint?: string }
/** Provider resmi: Base URL & nama variabel sudah diisi otomatis, pengguna hanya memasukkan API key. */
export const PROVIDERS = (): Prov[] => [
  { id: 'openrouter', name: 'OpenRouter', env: 'OPENROUTER_API_KEY', base: 'https://openrouter.ai/api/v1', type: 'openai' },
  { id: 'openai', name: 'OpenAI', env: 'OPENAI_API_KEY', base: 'https://api.openai.com/v1', type: 'openai' },
  { id: 'muse', name: 'Muse AI (Meta)', env: 'MUSE_API_KEY', base: process.env.MUSE_BASE_URL || 'https://api.meta.ai/v1', type: 'openai', hint: 'Model Muse (Spark / Wonder / Ember). Base URL bisa diganti lewat MUSE_BASE_URL bila memakai gateway/proxy.' },
  { id: 'anthropic', name: 'Anthropic', env: 'ANTHROPIC_API_KEY', base: 'https://api.anthropic.com/v1', type: 'anthropic' },
  { id: 'google', name: 'Google Gemini', env: 'GEMINI_API_KEY', base: 'https://generativelanguage.googleapis.com/v1beta/openai', type: 'openai' },
  { id: 'groq', name: 'Groq', env: 'GROQ_API_KEY', base: 'https://api.groq.com/openai/v1', type: 'openai' },
  { id: 'deepseek', name: 'DeepSeek', env: 'DEEPSEEK_API_KEY', base: 'https://api.deepseek.com/v1', type: 'openai' },
  { id: 'mistral', name: 'Mistral', env: 'MISTRAL_API_KEY', base: 'https://api.mistral.ai/v1', type: 'openai' },
  { id: 'xai', name: 'xAI (Grok)', env: 'XAI_API_KEY', base: 'https://api.x.ai/v1', type: 'openai' },
  { id: 'togetherai', name: 'Together AI', env: 'TOGETHER_API_KEY', base: 'https://api.together.xyz/v1', type: 'openai' },
  { id: 'fireworks', name: 'Fireworks AI', env: 'FIREWORKS_API_KEY', base: 'https://api.fireworks.ai/inference/v1', type: 'openai' },
  { id: 'cerebras', name: 'Cerebras', env: 'CEREBRAS_API_KEY', base: 'https://api.cerebras.ai/v1', type: 'openai' },
  { id: 'ollama', name: 'Ollama (lokal)', env: 'OLLAMA_API_KEY', base: 'http://localhost:11434/v1', type: 'openai', local: true, hint: 'Tanpa API key. Pastikan Ollama berjalan.' },
  { id: 'lmstudio', name: 'LM Studio (lokal)', env: 'LMSTUDIO_API_KEY', base: 'http://localhost:1234/v1', type: 'openai', local: true, hint: 'Tanpa API key. Aktifkan server lokal di LM Studio.' },
  { id: 'local8080', name: 'Server lokal (OpenAI-compatible)', env: 'LOCAL_API_KEY', base: 'http://127.0.0.1:8080/v1', type: 'openai', local: true, hint: 'Tanpa API key. Base URL bisa diganti, mis. http://127.0.0.1:8080 atau http://127.0.0.1:8080/v1.' },
  { id: 'chatnus', name: 'Gateway ChatNUS (lokal)', env: 'CHATNUS_API_KEY', base: 'http://localhost:' + PORT + '/v1', type: 'openai', local: true, hint: 'Pakai API key nus-… dari Endpoint & Key; nama combo = model.' }
];

export interface AgentMap { mode: 'file' | 'env'; key?: string; base?: string; model?: string; prefix?: string; stripV1?: boolean; native?: string; types?: string[]; note?: string }
/** Cara tiap agent membaca konfigurasi: file (OpenCode, Hermes) atau variabel lingkungan. */
export const AGENT_MAP: Record<string, AgentMap> = {
  opencode: { mode: 'file' },
  hermes: { mode: 'file' },
  claude: { mode: 'env', key: 'ANTHROPIC_API_KEY', base: 'ANTHROPIC_BASE_URL', model: 'ANTHROPIC_MODEL', stripV1: true, native: 'anthropic', types: ['anthropic'], note: 'Claude Code butuh endpoint kompatibel Anthropic (/v1/messages).' },
  codex: { mode: 'env', key: 'OPENAI_API_KEY', base: 'OPENAI_BASE_URL', model: '', native: 'openai', note: 'Model Codex dipilih lewat config/flag Codex sendiri.' },
  geminicli: { mode: 'env', key: 'GEMINI_API_KEY', base: 'GOOGLE_GEMINI_BASE_URL', model: 'GEMINI_MODEL', native: 'google', types: ['gemini'], note: 'Gemini CLI memakai API native Gemini.' },
  aider: { mode: 'env', key: 'OPENAI_API_KEY', base: 'OPENAI_API_BASE', model: 'AIDER_MODEL', prefix: 'openai/', note: 'Aider memakai format model litellm (openai/<model>).' },
  qwen: { mode: 'env', key: 'OPENAI_API_KEY', base: 'OPENAI_BASE_URL', model: 'OPENAI_MODEL' }
};
export const GENERIC_MAP: AgentMap = { mode: 'env', key: 'OPENAI_API_KEY', base: 'OPENAI_BASE_URL', model: 'OPENAI_MODEL', note: 'Agent ini belum punya pemetaan khusus: dipakai variabel standar OpenAI. Ubah di Isian / JSON bila agent memakai nama lain.' };
