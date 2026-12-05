import fs from 'node:fs';
import path from 'node:path';
import { DATA_DIR } from './config';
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


/** Skrip install Hermes untuk Windows: pra-cek jaringan, bersihkan sisa proses lama, anti-macet, dan coba ulang otomatis. */
const HERMES_PS1 = String.raw`# ChatNUS: pemasang Hermes Agent (Windows)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$env:GIT_TERMINAL_PROMPT = '0'
$env:GCM_INTERACTIVE = 'never'
$env:GIT_HTTP_LOW_SPEED_LIMIT = '1000'
$env:GIT_HTTP_LOW_SPEED_TIME = '120'
$env:UV_HTTP_TIMEOUT = '300'
$env:PYTHONUTF8 = '1'
$hHome = Join-Path $env:LOCALAPPDATA 'hermes'
$hBin = Join-Path $hHome 'bin'
function Say($m) { Write-Host ('[ChatNUS] ' + $m) }
function Test-Url($u) {
  try {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $null = Invoke-WebRequest -Uri $u -Method Head -UseBasicParsing -TimeoutSec 20
    Say ('OK      ' + $u + ' (' + $sw.ElapsedMilliseconds + ' ms)'); return $true
  } catch {
    if ($_.Exception.Response) { Say ('OK      ' + $u + ' (server menjawab)'); return $true }
    Say ('GAGAL   ' + $u + ' : ' + $_.Exception.Message); return $false
  }
}
function Clear-Stale {
  Get-Process -Name git, git-remote-https -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like ($hHome + '*') } | Stop-Process -Force -ErrorAction SilentlyContinue
  foreach ($d in @($hHome, (Join-Path $hHome 'tools'), $env:TEMP)) {
    if (-not (Test-Path $d)) { continue }
    Get-ChildItem -Path $d -Directory -Force -ErrorAction SilentlyContinue | Where-Object {
      $_.Name -like '.hermes-clone-*' -or $_.Name -like 'hermes-*-bootstrap-*' -or $_.Name -like '.staging-git-bootstrap-*'
    } | ForEach-Object { Say ('Hapus sisa proses lama: ' + $_.FullName); Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
  }
}
Say 'Memeriksa koneksi ke server yang dibutuhkan...'
$reach = $true
foreach ($u in @('https://github.com', 'https://raw.githubusercontent.com', 'https://pypi.org')) { if (-not (Test-Url $u)) { $reach = $false } }
if (-not $reach) { Say 'Sebagian server tidak terjangkau. Coba VPN / DNS 1.1.1.1 / proxy (set HTTPS_PROXY), lalu ulangi. Tetap dicoba...' }
$url = 'https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1'
$max = 3
$done = $false
for ($i = 1; ($i -le $max) -and (-not $done); $i++) {
  Say ('Percobaan ' + $i + ' dari ' + $max)
  Clear-Stale
  $tmp = Join-Path $env:TEMP ('hermes-install-' + $PID + '.ps1')
  try {
    $txt = Invoke-RestMethod -Uri $url -TimeoutSec 90
    [IO.File]::WriteAllText($tmp, [string]$txt, (New-Object Text.UTF8Encoding $true))
  } catch {
    Say ('Gagal mengunduh installer: ' + $_.Exception.Message)
    Start-Sleep -Seconds 5
    continue
  }
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tmp -NonInteractive -Verbose
  $code = $LASTEXITCODE
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  if (Test-Path (Join-Path $hBin 'hermes.exe')) { $done = $true }
  elseif ($i -lt $max) { Say ('Belum berhasil (kode ' + $code + '). Mengulang dalam 5 detik...'); Start-Sleep -Seconds 5 }
}
if ($done) {
  Say ('SELESAI: hermes terpasang di ' + $hBin)
  try { & (Join-Path $hBin 'hermes.exe') --version } catch {}
  exit 0
}
Say 'GAGAL setelah beberapa percobaan. Periksa baris GAGAL di atas (koneksi ke github.com / pypi.org), lalu klik Install lagi.'
exit 1
`;
function hermesWinCmd(): string {
  const dir = path.join(DATA_DIR, 'scripts'), f = path.join(dir, 'install-hermes.ps1');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(f, '\uFEFF' + HERMES_PS1.replace(/\r?\n/g, '\r\n'), 'utf8'); // BOM agar PowerShell 5.1 membaca UTF-8
  return `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "${f}"`;
}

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
  if (win && 'ps' in k && k.ps) { // installer PowerShell resmi: jalur utama di Windows (tanpa WSL / Git Bash)
    if (d.id === 'hermes') return { cmd: hermesWinCmd(), supported: true, shell: 'default',
      note: 'Windows native (beta resmi). Skrip ChatNUS memeriksa koneksi GitHub/PyPI, membersihkan sisa proses lama, lalu mencoba sampai 3 kali. Tahap unduh bisa beberapa menit.' };
    return { cmd: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; ${k.ps}"`, supported: true, shell: 'default',
      note: 'Windows native.' };
  }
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
