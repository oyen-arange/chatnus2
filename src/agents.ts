import { Env, which, winBash, wslList } from './platform';

type Kind = { npm: string } | { pip: string } | { sh: string; ps?: string } | { note: string };
interface AgentDef { id: string; name: string; bin: string; run: string; kind: Kind }

// Katalog sama dengan daftar AI Agent di antarmuka. {goal} diganti saat dijalankan.
const A = (id: string, name: string, bin: string, run: string, kind: Kind): AgentDef => ({ id, name, bin, run, kind });
export const CATALOG: AgentDef[] = [
  A('claude', 'Claude Code', 'claude', 'claude -p {goal}', { npm: '@anthropic-ai/claude-code' }),
  A('codex', 'Codex CLI', 'codex', 'codex exec {goal}', { npm: '@openai/codex' }),
  A('geminicli', 'Gemini CLI', 'gemini', 'gemini -p {goal}', { npm: '@google/gemini-cli' }),
  A('deepseekharness', 'DeepSeek Harness', 'dsh', 'dsh headless {goal}', { npm: '@deepseek-ai/dsh' }),
  A('hermes', 'Hermes Agent', 'hermes', 'hermes chat -q {goal}', { sh: 'curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash', ps: '& ([scriptblock]::Create((irm https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1))) -NonInteractive' }),
  A('openclaw', 'OpenClaw', 'openclaw', 'openclaw agent --message {goal}', { npm: 'openclaw@latest' }),
  A('opencode', 'OpenCode', 'opencode', 'opencode run {goal}', { npm: 'opencode-ai' }),
  A('aider', 'Aider', 'aider', 'aider --yes --message {goal}', { pip: 'aider-chat' }),
  A('cursor', 'Cursor Agent', 'cursor-agent', 'cursor-agent -p {goal}', { sh: 'curl https://cursor.com/install -fsS | bash' }),
  A('cline', 'Cline', 'cline', 'cline {goal}', { npm: 'cline' }),
  A('droid', 'Factory Droid', 'droid', 'droid exec {goal}', { sh: 'curl -fsSL https://app.factory.ai/cli | sh' }),
  A('kilo', 'Kilo Code', 'kilocode', 'kilocode --auto {goal}', { npm: '@kilocode/cli' }),
  A('copilot', 'GitHub Copilot', 'copilot', 'copilot -p {goal}', { npm: '@github/copilot' }),
  A('qwen', 'Qwen Code', 'qwen', 'qwen -p {goal}', { npm: '@qwen-code/qwen-code' }),
  A('iflow', 'iFlow CLI', 'iflow', 'iflow -p {goal}', { npm: '@iflow-ai/iflow-cli' }),
  A('kiro', 'Kiro CLI', 'kiro-cli', 'kiro-cli chat --no-interactive {goal}', { sh: 'curl -fsSL https://cli.kiro.dev/install | bash' }),
  A('goose', 'Goose', 'goose', 'goose run -t {goal}', { sh: 'curl -fsSL https://github.com/block/goose/releases/download/stable/download_cli.sh | bash' }),
  A('amp', 'Amp', 'amp', 'amp -x {goal}', { npm: '@sourcegraph/amp' }),
  A('crush', 'Crush', 'crush', 'crush run {goal}', { npm: '@charmland/crush' }),
  A('auggie', 'Auggie', 'auggie', 'auggie -p {goal}', { npm: '@augmentcode/auggie' }),
  A('vibe', 'Mistral Vibe', 'vibe', 'vibe -p {goal}', { pip: 'mistral-vibe' }),
  A('continue', 'Continue CLI', 'cn', 'cn -p {goal}', { npm: '@continuedev/cli' }),
  A('antigravity', 'Antigravity', 'antigravity', 'antigravity chat {goal}', { note: 'Pasang manual dari antigravity.google lalu sesuaikan perintahnya.' })
];

export interface InstallPlan { cmd: string; supported: boolean; note: string; shell: 'default' | 'powershell' }

/** Pilih perintah install sesuai lingkungan: Windows CMD/PowerShell, Linux/macOS, atau Termux. */
export async function plan(d: AgentDef, e: Env): Promise<InstallPlan> {
  const k = d.kind, win = e.platform === 'win32', tx = e.termux;
  if ('note' in k) return { cmd: '', supported: false, note: k.note, shell: 'default' };
  if ('npm' in k) {
    const pre = tx ? '' : '';
    return { cmd: `${pre}npm i -g ${k.npm}`, supported: true, shell: 'default',
      note: tx ? 'Termux: pastikan nodejs terpasang (pkg install nodejs). Sebagian agent belum mendukung Android.' : win ? 'Windows: jalankan backend dari terminal dengan izin menulis ke folder npm global.' : '' };
  }
  if ('pip' in k) {
    if (win) return { cmd: `python -m pip install ${k.pip}`, supported: true, note: 'Butuh Python 3 di PATH.', shell: 'default' };
    if (tx) return { cmd: `pkg install -y python && pip install ${k.pip}`, supported: true, note: 'Beberapa paket Python butuh kompilasi di Termux.', shell: 'default' };
    return { cmd: `python3 -m pip install --user ${k.pip}`, supported: true, note: '', shell: 'default' };
  }
  if (win && 'ps' in k && k.ps) // installer PowerShell resmi: jalur utama di Windows (tanpa WSL / Git Bash)
    return { cmd: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; ${k.ps}"`, supported: true, shell: 'default',
      note: 'Windows native (beta resmi), mode tanpa wizard (-NonInteractive): API key diisi lewat ChatNUS. Tahap unduh Git/Python bisa beberapa menit; ukuran unduhan tampil di kotak keluaran.' };
  if (win) {
    const wb = await winBash(), q = k.sh.replace(/"/g, '\\"');
    if (!wb) return { cmd: k.sh, supported: false, shell: 'default',
      note: 'Installer ini berbasis bash dan WSL / Git Bash tidak terdeteksi. Pasang WSL (wsl --install di PowerShell admin) atau Git for Windows, lalu klik Cek ulang.' };
    if (wb.kind === 'wsl') return { cmd: `wsl.exe -e bash -lc "${q}"`, supported: true, shell: 'default',
      note: 'Windows: dipasang di dalam WSL. Saat dipakai dari Combo, agent dijalankan lewat WSL otomatis.' };
    return { cmd: `"${wb.path}" -lc "${q}"`, supported: true, shell: 'default',
      note: 'Git Bash terdeteksi, tetapi banyak installer menolaknya (platform MINGW). Jika gagal, pasang WSL (wsl --install) lalu coba lagi.' };
  }
  const pre = tx ? 'pkg install -y curl && ' : '';
  return { cmd: pre + k.sh, supported: true, shell: 'default',
    note: tx ? 'Termux (Android): biner rilis Linux sering tidak berjalan di Android, hasil tidak dijamin.' : '' };
}

export async function status(e: Env) {
  const wsl = e.platform === 'win32' && (await winBash())?.kind === 'wsl' ? await wslList(CATALOG.map(d => d.bin)) : new Set<string>();
  return Promise.all(CATALOG.map(async d => {
    const path = (await which(d.bin)) || (wsl.has(d.bin) ? 'wsl:' + d.bin : null);
    return { id: d.id, name: d.name, bin: d.bin, run: d.run, installed: !!path, path, install: await plan(d, e) };
  }));
}
export const find = (id: string): AgentDef | undefined => CATALOG.find(x => x.id === id);
