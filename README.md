[README.md](https://github.com/user-attachments/files/35837343/README.md)
# ChatNUS: web + backend lokal (Node.js / TypeScript)

Antarmuka `public/index.html` terhubung ke backend di `localhost`. Backend **tanpa dependensi runtime** (hanya modul bawaan Node), jadi aman di Windows, Linux, macOS, dan Termux.

## Struktur

```
chatnus/
├─ package.json  tsconfig.json  .env.example  .gitignore
├─ public/index.html        # frontend (sudah disambungkan ke backend)
├─ skills/ringkas-kode/     # contoh skill: SKILL.md + run.js
├─ scripts/dev.js           # mode dev: kompilasi ulang + restart otomatis
├─ workspace/               # folder kerja terminal & agent
├─ data/                    # (otomatis, di-gitignore) token, key, combo, usage, log
└─ src/
   ├─ server.ts       # HTTP, auth, router, static + SSE log
   ├─ config.ts       # env, path, token (acak, tersimpan di data/config.json)
   ├─ util.ts  store.ts   # helper HTTP, penyimpanan JSON atomik (0600)
   ├─ logs.ts         # Console Log: buffer, riwayat (ndjson), SSE
   ├─ terminal.ts     # Terminal: job, poll, cancel, stdin, mode aman
   ├─ platform.ts     # deteksi Windows/Linux/macOS/WSL/Termux + shell
   ├─ agents.ts       # katalog AI Agent + rencana install per lingkungan
   ├─ gateway.ts      # Endpoint & Key, Combo (fallback/round/fusion), /v1 OpenAI-compatible
   ├─ quota.ts        # Quota Tracker: request/token per provider/model/key, limit, cooldown 429
   ├─ tokensaver.ts   # Token Saver: RTK + Caveman + Ponytail
   └─ skills.ts       # Skill: kelola, impor URL, jalankan, suntik ke prompt
```

## Menjalankan

Syarat: Node.js 18.17+ dan git.

**Windows (CMD atau PowerShell)**
```
git clone <URL-REPO-ANDA> chatnus
cd chatnus
npm install
npm start
```
**Linux / macOS**: perintah sama di terminal.

**Termux (Android)**
```
pkg update -y && pkg install -y nodejs git
git clone <URL-REPO-ANDA> chatnus && cd chatnus
npm install && npm start
```
Buka `http://localhost:8787`. Mode pengembangan: `npm run dev`. Jalankan di port lain: `PORT=9000 npm start` (Windows CMD: `set PORT=9000 && npm start`).

Token dibuat acak saat pertama jalan. Halaman yang dibuka dari komputer yang sama otomatis terhubung. Akses dari perangkat lain: set `HOST=0.0.0.0`, lalu masukkan token yang tercetak di log (juga di `data/config.json`) pada panel "Sambungan bridge".

## Peta fitur

| Fitur | Backend | Antarmuka |
|---|---|---|
| Console Log | `GET /logs?since=`, `GET /api/logs/stream` (SSE), `/api/logs/history` | menu Console Log |
| Terminal | `/exec/start`, `/exec/poll`, `/exec/cancel`, `/exec/input`, `/exec`, `/cwd`, `/jobs` | Console Log (input perintah) |
| Combo | `PUT /api/combos`, `/v1/chat/completions` (nama combo = `model`) | menu Combo |
| Endpoint & Key | `PUT /api/providers/:id`, `POST /api/apikeys`, `GET /api/gateway` (key dimask) | menu Endpoint & Key |
| Quota Tracker | `GET /api/quota`, `PUT /api/quota/limits/:provider`, `/nus/status` | menu Quota Tracker |
| Token Saver | `PUT /api/saver`, `POST /api/saver/preview` | menu Token Saver |
| Skill | `/api/skills` (GET), `/api/skills/:nama` (GET/PUT/DELETE), `/toggle`, `/run`, `/install` | menu Skill > Skill lokal |
| Install AI Agent | `GET /api/agents`, `POST /api/agents/:id/install` | dialog Install agent |

Semua endpoint (kecuali halaman statis) butuh `Authorization: Bearer <token>`. `/v1/*` memakai API key `nus-...`.

### Install AI Agent sesuai lingkungan
`GET /api/agents` mendeteksi OS, shell, dan Termux, memeriksa agent yang sudah terpasang, lalu memberi perintah install yang cocok:
npm (`npm i -g ...`) di semua OS, pip (`python -m pip` di Windows, `pkg install python` di Termux), dan installer `curl | bash` di Linux/macOS/Termux. Di Windows installer bash ditandai tidak didukung (pakai WSL/Git Bash). Dialog Install di antarmuka memakai perintah ini otomatis dan masih bisa diedit.

### Skill
Skill = folder `skills/<nama>/SKILL.md` (frontmatter `name`, `description`) + opsional `run.js|py|sh|ps1|cmd`. Skrip dijalankan tanpa shell, dengan env `SKILL_INPUT`, `SKILL_ARGS_JSON`, `SKILL_DIR`. Skill aktif disuntikkan ke system prompt untuk combo yang punya properti `"skills": true` (atau daftar nama), atau untuk semua combo lewat `PUT /api/settings {"injectSkills":true}`.

## Keamanan (baca ini)
- Bawaan `HOST=127.0.0.1`: hanya komputer ini. Token acak per instalasi (token lama yang tertanam di HTML dihapus).
- Key provider tersimpan di `data/` (izin 0600), tidak pernah dikirim utuh ke browser oleh `/api/gateway`. Catatan: sinkron lama `/nus/sync` dari browser masih mengirim key yang tersimpan di browser ke backend.
- `/api/bootstrap` (pemberi token otomatis) hanya melayani halaman lokal dengan Host `localhost` dan menolak asal lintas-situs.
- Terminal menjalankan perintah shell sungguhan. `IB_SAFE_MODE=1` hanya memblokir pola jelas merusak (`rm -rf /`, `mkfs`, `shutdown`, dst.); ini **bukan sandbox**. Perlindungan utamanya: token, `127.0.0.1`, timeout, batas job, dan token admin dilepas dari env proses anak. Matikan penuh dengan `IB_TERMINAL=0`.
- Jika dibuka ke internet, wajib HTTPS lewat reverse proxy dan token kuat.
