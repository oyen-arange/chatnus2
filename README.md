# ChatNUS — Panduan Pemakaian Lengkap

ChatNUS adalah antarmuka web untuk AI (chat, gateway multi-provider, AI Agent) yang ditemani **backend lokal Node.js / TypeScript**. Backend itu menjalankan hal-hal yang tidak bisa dilakukan browser: terminal, penyimpanan key, routing model, pelacakan kuota, instalasi AI Agent, dan pengelolaan Skill / MCP.

Semua berjalan di komputer atau HP kamu sendiri. Tidak ada server ChatNUS pihak ketiga.

## Daftar isi
1. [Cara kerja singkat](#1-cara-kerja-singkat)
2. [Persiapan](#2-persiapan)
3. [Instalasi: dari git clone sampai jalan](#3-instalasi-dari-git-clone-sampai-jalan)
4. [Tur 5 menit: pertama kali memakai](#4-tur-5-menit-pertama-kali-memakai)
5. [Penjelasan fitur](#5-penjelasan-fitur)
6. [Memakai gateway dari aplikasi lain (API /v1)](#6-memakai-gateway-dari-aplikasi-lain-api-v1)
7. [Sidecar Go: streaming super cepat (opsional)](#7-sidecar-go-streaming-super-cepat-opsional)
8. [Konfigurasi `.env`](#8-konfigurasi-env)
9. [Struktur folder dan data](#9-struktur-folder-dan-data)
10. [Keamanan](#10-keamanan)
11. [Update, backup, dan hapus](#11-update-backup-dan-hapus)
12. [Pemecahan masalah](#12-pemecahan-masalah)
13. [Referensi API ringkas](#13-referensi-api-ringkas)

---

## 1. Cara kerja singkat

```
Browser (antarmuka)  ──►  Backend Node.js (localhost:8787)  ──►  Provider AI (OpenRouter, OpenAI, dst.)
                              │   ├─ Terminal & Console Log
                              │   ├─ Endpoint & Key, Combo, Quota, Token Saver
                              │   ├─ AI Agent (install & jalankan), Skill, MCP
                              │   └─ /v1/chat/completions (gateway untuk aplikasi lain)
                              └──►  (opsional) Sidecar Go :8788  ──►  jalur streaming cepat
```

- Halaman web dilayani langsung oleh backend, jadi **buka saja `http://localhost:8787`** dan semuanya otomatis terhubung (token terisi sendiri).
- Backend tidak butuh dependensi runtime selain Node.js, sehingga ringan di Windows, Linux, macOS, dan Termux.

## 2. Persiapan

| Kebutuhan | Keterangan |
|---|---|
| **Node.js 18.17 atau lebih baru** | Cek: `node -v` |
| **git** | Cek: `git --version` |
| Internet | Untuk memasang paket npm, memuat library antarmuka dari CDN, dan memanggil provider AI |
| (Opsional) **Go 1.21+** | Hanya bila ingin sidecar streaming Go ([bagian 7](#7-sidecar-go-streaming-super-cepat-opsional)) |

Memasang yang kurang:
- **Windows:** unduh Node.js LTS dari https://nodejs.org dan Git dari https://git-scm.com (atau `winget install OpenJS.NodeJS.LTS Git.Git`). Tutup lalu buka ulang CMD setelah memasang.
- **Linux (Debian/Ubuntu):** `sudo apt install nodejs npm git` (pastikan versi Node ≥ 18; bila lebih lama pakai https://nodejs.org atau `nvm`).
- **macOS:** `brew install node git`
- **Termux (Android):** `pkg update -y && pkg install -y nodejs git`

## 3. Instalasi: dari git clone sampai jalan

### 3.1 Windows (CMD atau PowerShell)
```bat
git clone https://github.com/oyen-arange/chatnus2.git
cd chatnus2
npm install
npm start
```
> Ganti URL dengan alamat repo kamu. Nama folder mengikuti nama repo (di contoh: `chatnus2`).

### 3.2 Linux / macOS
```bash
git clone https://github.com/oyen-arange/chatnus2.git
cd chatnus2
npm install
npm start
```

### 3.3 Termux (Android)
```bash
pkg update -y && pkg install -y nodejs git
git clone https://github.com/oyen-arange/chatnus2.git
cd chatnus2
npm install
npm start
```
Tips Termux: jalankan `termux-wake-lock` agar proses tidak dimatikan saat layar padam, dan buka `http://localhost:8787` di browser HP.

### 3.4 Apa yang terjadi saat `npm start`
1. `npm start` mengompilasi TypeScript (`tsc`) ke folder `dist/`, lalu menjalankan `node dist/server.js`. Saat server menyala, `multi-account-museai.js` (pool Muse AI multi-akun) langsung aktif di dalam server yang sama — tidak perlu proses atau perintah tambahan, termasuk setelah `git clone` di laptop maupun Termux.
2. Terminal menampilkan, kurang lebih:
   ```
   ChatNUS aktif di http://127.0.0.1:8787
   Workspace: ...\workspace | data: ...\data | terminal: aktif | mode aman: ya
   Lingkungan: windows / cmd / Node v22...
   Token (untuk akses jarak jauh): ib_xxxxxxxx...
   ```
3. **Biarkan jendela terminal tetap terbuka.** Menutupnya (atau `Ctrl+C`) menghentikan ChatNUS.
4. Buka **http://localhost:8787** di browser.

Token dibuat acak saat pertama kali jalan dan disimpan di `data/config.json`. Untuk pemakaian di komputer yang sama kamu **tidak perlu mengisi token apa pun**.

### 3.5 Mode pengembangan
`npm run dev` mengompilasi ulang dan me-restart server otomatis setiap file `src/` berubah.

### 3.6 Mengganti port atau membuka ke jaringan
```bat
:: Windows CMD
set PORT=9000 && npm start
```
```bash
# Linux / macOS / Termux
PORT=9000 npm start
HOST=0.0.0.0 npm start     # bisa diakses dari perangkat lain di jaringan (baca bagian Keamanan)
```
Atau isi `.env` (salin dari `.env.example`).

---

## 4. Tur 5 menit: pertama kali memakai

Tujuan: membuat satu gateway sendiri lalu mencobanya.

1. **Buka** `http://localhost:8787`. Di sidebar buka **Console Log**: harus muncul status **Terhubung** dan info sistem (mis. `Windows · cmd.exe · Node ...`). Itu tanda backend aktif.
2. **Endpoint & Key** → tambahkan provider: isi **Base URL** (contoh OpenRouter: `https://openrouter.ai/api/v1`) dan **API key** dari akun provider kamu.
3. Di halaman yang sama, buat **API key gateway** (berawalan `nus-`). Salin dan simpan, karena key ini hanya tampil utuh sekali.
4. **Combo** → buat combo baru, mis. `utama`, lalu pilih satu atau beberapa model dari provider tadi. Urutan menentukan fallback.
5. **Coba lewat curl** (ganti `nus-...` dan nama combo):
   ```bash
   curl http://localhost:8787/v1/chat/completions \
     -H "Authorization: Bearer nus-..." -H "Content-Type: application/json" \
     -d '{"model":"utama","messages":[{"role":"user","content":"Halo!"}]}'
   ```
   Windows CMD:
   ```bat
   curl.exe http://localhost:8787/v1/chat/completions -H "Authorization: Bearer nus-..." -H "Content-Type: application/json" -d "{\"model\":\"utama\",\"messages\":[{\"role\":\"user\",\"content\":\"Halo!\"}]}"
   ```
6. Buka **Quota Tracker**: pemakaian dan kartu **Token realtime** akan terisi.

Setelah itu, jelajahi fitur lain di bagian berikutnya.

---

## 5. Penjelasan fitur

### 5.1 Console Log (log live + terminal)
Menu **Console Log** adalah jendela terminal sekaligus log semua proses backend (install agent, perintah yang kamu ketik, kegiatan gateway, sidecar).

- **Status koneksi** di atas: *Terhubung* berarti backend terdeteksi. Panel **Sambungan bridge** bawaannya *Backend lokal (otomatis)*, tidak perlu isi apa-apa. Pilih **Kustom** hanya bila ingin terhubung ke ChatNUS di VPS / perangkat lain (isi alamat dan token).
- **Mengetik perintah:** isi kolom perintah di bawah, tekan Enter. Perintah dijalankan di folder `workspace` (atau folder terakhir yang kamu `cd`). Tombol **Ctrl+C** menghentikan perintah yang berjalan. Jika sebuah perintah sedang menunggu input, teks yang kamu ketik dikirim sebagai jawabannya. Ada juga tombol pintas (`ls -la`, `pwd`, `node -v`, ...).
- **Filter:** Semua / Error / Warn / Info / Job, kolom cari, auto-scroll, jeda, bersihkan, unduh log.
- **Tampilan menyesuaikan perangkat:** jendela **CMD** di Windows, terminal **Linux** bergaya Ubuntu, **macOS**, dan **Termux** (lengkap dengan baris tombol ekstra: ESC, `/`, `-`, HOME, panah, END, PGUP/PGDN, TAB, `^C`, `|`).
- **Ikon palet** di bar judul: ganti tampilan, pilih **latar** (Midnight, Aurora, Sunset, Ocean, Neon, Karbon, Matrix, atau **gambar sendiri**), atur kegelapan latar dan ukuran teks, tampilkan waktu & tag. Tombol bar judul: ciutkan, layar penuh (`Esc` untuk keluar). Pilihan tersimpan di browser.
- Riwayat log tersimpan di `data/logs.ndjson`, jadi tidak hilang saat server di-restart. Rahasia (API key) disamarkan di log.

### 5.2 Endpoint & Key
Mengelola provider dan key.
- **Provider:** nama, Base URL (kompatibel OpenAI), dan satu atau lebih API key. Beberapa key pada satu provider dipakai bergiliran, dan key yang kena limit (429) otomatis diistirahatkan sementara.
- **Muse AI (Meta):** sudah tersedia sebagai provider di **Platform AI**, pemilih model **Combo**, dan **Quota Tracker**. Base URL bawaannya `https://api.meta.ai/v1`; isi API key Muse, lalu model (mis. `muse-spark-1.3`) dimuat dari `/models` atau diketik manual. Bila memakai gateway/proxy kompatibel OpenAI, atur `MUSE_BASE_URL` di `.env`.
- **API key gateway (`nus-...`):** dipakai aplikasi lain untuk memanggil `/v1`. Bisa dibuat banyak dan dihapus kapan saja.
- Key provider disimpan di `data/` (izin 0600) dan **tidak pernah dikirim utuh kembali ke browser** oleh endpoint daftar; yang tampil hanya bentuk samaran (`sk-…abcd`).

### 5.3 Combo (routing model)
Combo = nama model virtual berisi daftar model sungguhan. Aplikasi cukup memakai nama combo sebagai `model`.

| Strategi | Perilaku |
|---|---|
| **fallback** (bawaan) | Coba model pertama; bila gagal, lanjut ke berikutnya |
| **round** | Bergantian antar model agar beban merata |
| **fusion** | Beberapa model menjawab bersamaan, lalu satu model **hakim** menggabungkannya jadi satu jawaban |

Hal lain:
- **AI Agent bisa menjadi anggota combo** (mis. OpenCode atau Hermes), sehingga permintaan dijawab oleh agent CLI.
- **Adapter vision / audio:** permintaan yang berisi gambar atau audio otomatis dialihkan ke model yang kamu tandai mendukung itu.
- Fallback terjadi sebelum jawaban mulai dikirim; setelah streaming berjalan, jawaban tidak dialihkan di tengah jalan.

### 5.4 Quota Tracker
- Menghitung **permintaan dan token** per provider, model, dan key, termasuk saat streaming.
- Kartu **Token realtime** menampilkan token masuk → keluar dan kecepatan (tok/dtk) tiap permintaan yang sedang berjalan, serta total sesi. Badge menunjukkan apakah jalur **Go** atau **Node** yang dipakai.
- Mengatur batas harian per provider lewat API (contoh, 500 permintaan/hari, reset 00:00 UTC):
  ```bash
  curl -X PUT http://localhost:8787/api/quota/limits/openrouter -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" -d '{"reqPerDay":500,"tokPerDay":2000000,"resetHourUTC":0}'
  ```
  Provider yang melewati batas dilewati oleh combo.

### 5.5 Token Saver (hemat token)
Tiga cara menghemat, bisa dipakai bersamaan:
- **RTK:** merapikan output tool yang panjang (buang kode warna ANSI, baris kosong dan duplikat, pangkas bagian tengah yang sangat panjang).
- **Caveman** (`lite` / `full` / `ultra`): menambah instruksi agar model menjawab singkat. Kode dan perintah tetap utuh.
- **Ponytail:** instruksi agar model menulis kode seminimal mungkin.
Statistik penghematan tampil di halamannya.

### 5.6 Skill
Skill = paket instruksi (dan skrip opsional) untuk model. Struktur: `skills/<nama>/SKILL.md` (+ `run.js` / `run.py` / `run.sh` / `run.ps1` / `run.cmd` bila ada).

Menu **Skill → Skill lokal (backend)**:
- **+ Skill baru:** isi nama, deskripsi, instruksi, dan (opsional) skrip.
- **Pakai / Lepas (nonaktif):** skill aktif disuntikkan ke prompt untuk combo yang punya properti `skills`, atau ke semua combo bila `injectSkills` diaktifkan (`PUT /api/settings {"injectSkills":true}`).
- **Jalankan:** mengeksekusi skrip skill dengan input teks (tersedia sebagai `SKILL_INPUT`).
- **Hapus** membuang foldernya.

**Skill Hub (GitHub), realtime:**
1. Klik **Skill Hub (GitHub)** → tab **Skill**.
2. Ketik kata kunci (pencarian langsung ke GitHub, topik `agent-skills` / `claude-skills`) atau tempel `owner/repo` / URL repo.
3. Klik **Lihat skill** untuk melihat semua `SKILL.md` dalam repo, lalu **Pasang**. Skill tercatat sumbernya.
4. **Cek update** membandingkan versi terpasang dengan GitHub; **Perbarui** mengunduh yang terbaru.
> Skrip dari GitHub **tidak pernah** berjalan otomatis, hanya saat kamu menekan **Jalankan**. Baca isi skill sebelum memakainya.
> Tanpa login, GitHub membatasi pencarian (±10 per menit). Isi `GITHUB_TOKEN` di `.env` untuk batas lebih longgar.

**MCP:** tab **MCP** di Skill Hub mencari di registry MCP resmi. Pilih paket (npm / pypi / docker / remote), isi variabel yang diminta (mis. API key), lalu **Pasang & pakai**. Server MCP aktif ditulis ke `opencode.json` dan `.mcp.json` di `workspace`, dibaca oleh **OpenCode** dan **Claude Code**. **Lepas (nonaktif)** menghapusnya dari file itu; **Hapus** membuangnya sama sekali. Butuh `npx` (untuk npm), `uvx` (pypi), atau `docker` sesuai paket.

### 5.7 AI Agent (install dan pakai agent CLI)
Menu **AI Agent** berisi daftar agent (Claude Code, Codex, Gemini CLI, OpenCode, Hermes, Aider, dst.).

**Memasang agent baru**
1. Klik kartu agent → **Install baru**.
2. ChatNUS mendeteksi lingkunganmu (Windows / Linux / macOS / Termux) dan menampilkan perintah install yang cocok (bisa kamu edit). Klik **Install** dan ikuti kotak keluarannya. Bila installer bertanya sesuatu, jawab di kolom di bawah kotak.
3. Setelah selesai, agent otomatis terdeteksi dan terhubung.

Catatan per lingkungan:
- Agent berbasis **npm** (OpenCode, Gemini CLI, Codex, Claude Code, dst.) paling mudah di semua OS.
- **Windows:** installer berbasis `bash` memakai WSL / Git Bash bila ada. **Hermes** dipasang lewat skrip PowerShell khusus: memeriksa koneksi GitHub/PyPI, membersihkan sisa instalasi gagal, lalu mencoba hingga 3 kali. Proses bisa memakan beberapa menit; ukuran unduhan tampil di kotak keluaran.
- **Termux:** sebagian agent berupa biner Linux yang tidak jalan di Android. Agent npm/pip biasanya aman.

**Memilih provider dan memasukkan API key (langkah 3)**
- Pilih **provider resmi** → Base URL dan nama variabel terisi otomatis, kamu cukup mengisi **API key** (dan model bila perlu).
- Pilih **Lainnya (isi manual)** → isi **nama provider, Base URL, tipe API** (OpenAI / Anthropic-compatible), **model**, dan nama variabel key. Tombol **Ambil daftar** membaca daftar model dari provider.
- **Edit konfigurasi** (tab *Isian* dan *JSON / file*):
  - *Isian:* ubah Base URL, variabel lingkungan tambahan (`KEY=VALUE`), perintah menjalankan agent, dan folder kerja.
  - *JSON / file:* edit langsung `opencode.json` (OpenCode), `config.yaml` (Hermes), atau variabel lingkungan (agent lain).
- Klik **Simpan & terapkan** → file ditulis (cadangan `*.nus-bak`), lalu **Tes agent** untuk memastikan berjalan. Perubahan berlaku pada eksekusi berikutnya.

**Memakai agent:** dari chat / halaman AI Agent, atau jadikan anggota **Combo** supaya bisa dipanggil lewat `/v1`.

### 5.8 Muse AI Pool (multi-akun & berbagi token)

Pool akun Muse AI berbasis **session cookie / auth token dari bridge, bukan API key resmi**. Satu akun Muse sering kena limit; dengan pool, permintaan otomatis berpindah ke akun lain.

**Membuka:** menu **Plugin → Muse AI Pool**, atau API di bawah.

- **Data akun** tersimpan di `data/muse-pool.json` (izin 0600): `id`, `label`, `sessionCookie` / `authToken`, `status`, `tokenUsed`, `cooldownUntil`, statistik permintaan. Rahasia tidak dikirim utuh ke browser (hanya bentuk samaran).
- **Strategi rotasi:**
  | Strategi | Perilaku |
  |---|---|
  | `round-robin` | Bergiliran antar akun aktif |
  | `least-used` | Pilih akun aktif dengan pemakaian token paling sedikit |
  | `auto-fallback` | Utamakan akun yang menangani sesi (`x-mmuse-session`); bila kena limit, ganti akun aktif lain dan lanjutkan permintaan yang sama |
- **Cooldown otomatis:** balasan `429` / limit mengistirahatkan akun sementara (`Retry-After` dihormati; limit harian lebih lama), lalu router otomatis mencoba akun aktif lain. `401/402/403` (sesi kedaluwarsa/kredit habis) juga diistirahatkan. Bila **semua akun sedang cooldown**, permintaan dijawab `HTTP 429` dengan kode `all_cooldown` + header `Retry-After` dan pesan yang jelas.
- **Konteks tidak hilang:** header `x-mmuse-session` (dari klien) atau ID sesi turunan selalu diteruskan ke upstream, sehingga percakapan berlanjut meski pindah akun. Akun yang sukses menangani sesi diingat.
- **Log:** semua kegiatan berawalan `[muse-pool]` di Console Log (pemilihan akun, cooldown, perpindahan akun, ringkasan permintaan).
- **Berbagi token antar perangkat:** tombol **Ekspor JSON** (berisi rahasia) lalu **Salin**, pindahkan ke perangkat lain dan klik **Impor JSON (gabung)**. Akun dengan `id` sama diperbarui, bukan diduplikasi.
- **Transparan di combo & `/v1`:** provider `muse` otomatis memakai pool bila pool punya akun aktif; entri combo dengan provider `muse-pool` selalu memakai pool. Combo yang memuat pool otomatis dijalankan di jalur Node. Header `X-Nus-Pool-Account` menunjukkan akun yang melayani.
- **Bridge mandiri (opsional):** `npm run muse` (`node multi-account-museai.js`) menjalankan bridge di `127.0.0.1:8790` dengan endpoint yang sama (`/health`, `/v1/chat/completions`, `/api/muse/pool*`). Ini hanya perlu bila ingin memakai pool tanpa server ChatNUS utama.

Contoh API (ganti `<TOKEN>` dengan token admin):
```bash
# Lihat pool
curl http://localhost:8787/api/muse/pool -H "Authorization: Bearer <TOKEN>"
# Tambah akun
curl -X POST http://localhost:8787/api/muse/pool -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" \
  -d '{"action":"add","account":{"label":"Akun 1","sessionCookie":"session=...","authToken":""}}'
# Ubah strategi
curl -X POST http://localhost:8787/api/muse/pool -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" \
  -d '{"strategy":"auto-fallback"}'
# Reset cooldown satu akun / semua akun
curl -X POST http://localhost:8787/api/muse/pool/<id>/reset -H "Authorization: Bearer <TOKEN>"
curl -X POST http://localhost:8787/api/muse/pool/reset-all -H "Authorization: Bearer <TOKEN>"
```

### 5.9 Alight Motion (editor video & foto bertenaga AI)

Menu **Plugin → Alight Motion** membuka editor layar penuh di dalam ChatNUS. Detail lengkap ada di [`alight-motion/README.md`](alight-motion/README.md).

- **Impor** video, foto, audio (atau proyek `.alight.json`); media diproses di browser, tidak diunggah ke server.
- **Edit manual:** kanvas 9:16 / 1:1 / 16:9 (drag, skala, rotasi), timeline multi-track (trim, kecepatan, volume), layer teks/bentuk/emoji/judul, efek (vignette, grain, blur, glow, chromatic, shake, ...), animasi masuk/keluar, filter + keyframe.
- **AI edit dengan log terlihat:** tulis instruksi di panel **AI** (mis. *"buat sinematik atau tambahkan judul keren"*), lalu klik **Edit dengan AI**. Setiap langkah — pengiriman ke `/api/alight/ai`, jawaban AI, penguraian rencana, tiap operasi yang diterapkan, dan pembaruan XML — muncul di log. Bila AI belum tersedia (belum ada combo/key), editor memakai perencana lokal dan mencatatnya di log.
- **Render video:** Canvas 2D + `captureStream` + `MediaRecorder` (MP4/WebM sesuai browser).
- **Preset 5MB:** bitrate dihitung otomatis dari durasi agar ukuran hasil ≤ 5 MB.
- **Konversi XML preset + salin:** setelah render (atau lewat tombol **XML 5MB**), proyek dikonversi menjadi XML preset 5MB lalu otomatis disalin ke clipboard (best-effort) dan ditampilkan di kotak pratinjau untuk disalin/diunduh manual.
- **Engine:** TypeScript (`src/alightxml.ts`) dipakai secara bawaan; bila biner **Rust native** di `alight-motion/native` sudah dibangun (`cargo build --release`), server otomatis memakainya. Tanpa Rust/FFmpeg semuanya tetap berjalan.

### 5.10 Fitur lain di sidebar
**Usage** (ringkasan pemakaian), **Plugin**, **Platform AI** (menyimpan key platform), **Artefak**, **Audio**, dan **Riwayat** adalah bagian dari antarmuka ChatNUS dan memakai backend yang sama untuk hal-hal yang butuh akses sistem.

---

## 6. Memakai gateway dari aplikasi lain (API /v1)

ChatNUS menyediakan endpoint **kompatibel OpenAI**:

| Pengaturan di aplikasi klien | Nilai |
|---|---|
| Base URL | `http://localhost:8787/v1` (atau sidecar Go: `http://127.0.0.1:8788/v1`) |
| API key | `nus-...` (dari Endpoint & Key) |
| Model | nama **combo** kamu |

Endpoint: `GET /v1/models` (daftar combo) dan `POST /v1/chat/completions` (mendukung `"stream": true`).

Contoh streaming:
```bash
curl -N http://localhost:8787/v1/chat/completions \
  -H "Authorization: Bearer nus-..." -H "Content-Type: application/json" \
  -d '{"model":"utama","stream":true,"messages":[{"role":"user","content":"Ceritakan lelucon pendek"}]}'
```
Contoh Python (paket `openai`):
```python
from openai import OpenAI
c = OpenAI(base_url="http://localhost:8787/v1", api_key="nus-...")
for ch in c.chat.completions.create(model="utama", stream=True, messages=[{"role":"user","content":"Halo"}]):
    print(ch.choices[0].delta.content or "", end="")
```
Token Saver dan Skill yang aktif diterapkan otomatis pada permintaan lewat gateway.

---

## 7. Sidecar Go: streaming super cepat (opsional)

Sidecar Go (`sidecar/`) memegang koneksi ke provider dan meneruskan potongan SSE **tanpa buffering**, sambil menghitung token masuk/keluar bertahap. Node tetap pusat kontrol (key, combo, kuota); Go hanya jalur datanya. Tanpa Go, ChatNUS memakai jalur streaming Node, jadi fitur ini murni tambahan.

```bash
npm run build:go     # membangun bin/nusproxy-<os>-<arch>  (butuh Go 1.21+)
npm run test:go      # menjalankan tes Go
npm start            # log akan menampilkan: "Sidecar streaming Go dijalankan"
```
- Port sidecar = `PORT + 1` (bawaan 8788); ubah dengan `SIDECAR_PORT`. Matikan dengan `NUS_SIDECAR=0`.
- Combo `fusion` dan combo berisi agent CLI otomatis diteruskan ke Node.
- Termux: `pkg install golang`, lalu `npm run build:go`.
- Jika `go build` gagal, ChatNUS tetap berjalan normal tanpa sidecar.

---

## 8. Konfigurasi `.env`

Salin `.env.example` menjadi `.env`, ubah seperlunya. Semua opsional.

| Variabel | Bawaan | Fungsi |
|---|---|---|
| `PORT` | `8787` | Port server |
| `HOST` | `127.0.0.1` | `127.0.0.1` = hanya komputer ini; `0.0.0.0` = bisa diakses dari jaringan |
| `IB_TOKEN` | (acak) | Token admin tetap; kosong = dibuat otomatis di `data/config.json` |
| `IB_ROOT` | `./workspace` | Folder kerja terminal dan agent |
| `IB_SAFE_MODE` | `1` | `1` = blokir pola perintah yang jelas merusak; `0` = matikan |
| `IB_TERMINAL` | `1` | `0` = matikan seluruh fitur terminal |
| `IB_JOB_MINUTES` | `30` | Batas waktu satu tugas panjang (menit) |
| `IB_SKILLS` | `./skills` | Folder skill |
| `CORS_ORIGIN` | `*` | Asal CORS yang diizinkan (token tetap wajib) |
| `UPSTREAM_TIMEOUT_MS` | `300000` | Batas waktu permintaan ke provider (jalur Node) |
| `GITHUB_TOKEN` | kosong | Token GitHub untuk Skill Hub (batas pencarian lebih longgar) |
| `MUSE_API_KEY` | kosong | API key Muse AI (Meta) bila tidak diisi lewat antarmuka |
| `MUSE_BASE_URL` | `https://api.meta.ai/v1` | Base URL Muse AI alternatif (gateway/proxy kompatibel OpenAI) |
| `MUSE_POOL_MODEL` | `muse-spark-1.3` | Model bawaan pool Muse (bisa diubah dari UI/API) |
| `MUSE_POOL_DEFAULT_COOLDOWN` | `60` | Lama cooldown bawaan (detik) saat akun kena limit |
| `MUSE_POOL_BASE_URL` | kosong | Base URL upstream pool (kosong = pakai `MUSE_BASE_URL`, lalu `https://api.meta.ai/v1`) |
| `MUSE_POOL_DIR` / `MUSE_POOL_FILE` | `./data` / `data/muse-pool.json` | Lokasi penyimpanan data pool akun |
| `MUSE_POOL_PORT` / `MUSE_POOL_HOST` | `8790` / `127.0.0.1` | Alamat bridge mandiri `node multi-account-museai.js` |
| `MUSE_POOL_TOKEN` | kosong | Bila diisi, bridge mandiri mewajibkan `Authorization: Bearer <token>` |
| `ALIGHT_AI_KEY` / `OPENAI_API_KEY` | kosong | Cadangan AI editor Alight Motion bila combo ChatNUS belum ada |
| `ALIGHT_AI_BASE` / `ALIGHT_AI_MODEL` | `https://api.openai.com/v1` / `gpt-4o-mini` | Base URL & model cadangan editor Alight Motion |
| `NUS_SIDECAR` | aktif | `0` = jangan jalankan sidecar Go |
| `SIDECAR_PORT` / `SIDECAR_HOST` | `PORT+1` / `127.0.0.1` | Alamat sidecar Go |
| `HERMES_HOME` | otomatis | Folder konfigurasi Hermes bila bukan lokasi bawaan |
| `TTS_HOSTS` | `localhost:8788,127.0.0.1:8788` | Host server TTS lokal yang boleh di-proxy |
| `HTTPS_PROXY` | kosong | Proxy untuk unduhan (git, npm, installer agent) |

## 9. Struktur folder dan data

```
chatnus2/
├─ package.json  tsconfig.json  .env.example  README.md
├─ public/index.html          # antarmuka web
├─ public/alight-motion/      # editor Alight Motion (index.html, app.js, renderer.js, ai.js, nus-bridge.js)
├─ alight-motion/             # README, native/ (Rust opsional), ts/ (klien TypeScript)
├─ muse-pool.js               # penyimpanan & pemilihan akun Muse AI Pool (CommonJS)
├─ multi-account-museai.js    # router fallback/cooldown + bridge mandiri pool Muse
├─ src/                       # backend TypeScript
│  ├─ server.ts               # HTTP, auth, router, SSE
│  ├─ gateway.ts              # provider, key, combo, /v1, rencana untuk Go
│  ├─ terminal.ts  logs.ts    # terminal/job dan Console Log
│  ├─ agents.ts  agentcfg.ts  catalog.ts   # install agent, konfigurasi, katalog provider
│  ├─ quota.ts  meter.ts  tokensaver.ts    # kuota, token realtime, hemat token
│  ├─ skills.ts  hub.ts       # skill lokal, GitHub Hub, MCP
│  ├─ muse.ts                 # jembatan pool Muse (require multi-account-museai.js)
│  ├─ alightxml.ts  alightnative.ts   # XML preset 5MB & pemanggil engine Rust opsional
│  └─ platform.ts  sidecar.ts store.ts util.ts config.ts
├─ sidecar/                   # sidecar Go (opsional)
├─ scripts/                   # dev.js, build-go.js
├─ skills/                    # skill terpasang (contoh: ringkas-kode)
├─ workspace/                 # folder kerja terminal & agent
├─ bin/                       # biner sidecar Go (hasil build, tidak di-commit)
└─ data/                      # dibuat otomatis, tidak di-commit
```
Isi `data/`: `config.json` (token), `gateway.json` (provider, key, combo), `usage.json` (kuota), `tokensaver.json`, `skills.json`, `mcp.json`, `logs.ndjson`, `muse-pool.json` (akun pool Muse + sesi + cooldown), `scripts/install-hermes.ps1`.

## 10. Keamanan

- **Bawaan hanya lokal** (`127.0.0.1`). Token dibuat acak per instalasi; tidak ada token bawaan yang tertanam.
- Key provider disimpan di `data/` dengan izin 0600 dan tidak dikirim utuh ke browser. Rahasia disamarkan di Console Log.
- Halaman yang dibuka dari komputer yang sama mendapat token otomatis. Pemberian token hanya untuk Host `localhost` dan menolak permintaan lintas-situs.
- **Terminal menjalankan perintah sungguhan.** `IB_SAFE_MODE=1` hanya memblokir pola yang jelas merusak (mis. `rm -rf /`, `mkfs`, `shutdown`); itu **bukan sandbox**. Perlindungan utama adalah token dan binding ke localhost. Matikan total dengan `IB_TERMINAL=0`.
- Skill dari GitHub dan paket MCP adalah kode pihak ketiga: baca sebelum memakai. Skrip tidak pernah berjalan otomatis.
- Bila dibuka ke internet (`HOST=0.0.0.0`): wajib HTTPS lewat reverse proxy (Caddy / Nginx / tunnel) dan token yang kuat. Perangkat lain memasukkan token dari log server di panel *Sambungan bridge → Kustom*.

## 11. Update, backup, dan hapus

**Update**
```bash
git pull
npm install
npm start
```
Lalu tekan `Ctrl+F5` di browser.

**Backup:** salin folder `data/` (berisi key, combo, kuota), `skills/`, dan `.env`. Pulihkan dengan menyalinnya kembali.

**Reset:** hentikan server, hapus folder `data/`, jalankan lagi (token dan konfigurasi dibuat ulang).

**Hapus:** hentikan server lalu hapus folder proyek. Agent yang dipasang lewat ChatNUS (mis. `npm i -g ...`) dihapus dengan cara bawaan masing-masing (mis. `npm rm -g opencode-ai`).

## 12. Pemecahan masalah

| Gejala | Penyebab dan solusi |
|---|---|
| `npm error Missing script: "start"` | Kamu tidak berada di folder proyek yang benar, atau repo berisi file zip yang belum diekstrak. Pastikan `package.json` ada di folder tempat kamu menjalankan perintah (`dir` / `ls`). |
| Error TypeScript `Cannot find module './skills'` dan sejenisnya | Folder tercampur file proyek lama. Mulai dari folder kosong: ekstrak/clone ulang, jangan menimpa ke folder proyek lain. |
| `npm install` memasang paket aneh (mis. puppeteer) | `package.json` bukan milik ChatNUS (folder salah). Lihat baris di atas. |
| Console Log: *Token salah (401)* | Buka lewat `http://localhost:8787` (bukan alamat jaringan). Untuk server lain pilih **Kustom** dan isi token dari log server. |
| Port sudah dipakai (`EADDRINUSE`) | Ganti `PORT=9000`, atau hentikan proses lama (`Ctrl+C` di jendela sebelumnya). |
| Tampilan polos/berantakan | Antarmuka memuat beberapa library dari CDN; pastikan ada internet dan tidak diblokir. |
| Install agent terlihat macet | Baca baris `[xx dtk] ...` di kotak keluaran: ukuran yang naik berarti unduhan jalan. Bila tidak bertambah atau muncul `GAGAL https://github.com`, penyebabnya jaringan ke GitHub: coba VPN, DNS `1.1.1.1`, atau `HTTPS_PROXY`. Klik **Hentikan** lalu **Install** lagi (sisa proses lama dibersihkan otomatis). |
| Install Hermes lambat di Windows | Antivirus (Windows Defender) bisa memperlambat unduhan/ekstraksi. Tunggu atau tambahkan pengecualian untuk `%LOCALAPPDATA%\hermes`. |
| *Agent terpasang tapi tidak terbaca* | Klik **Cek ulang** (PATH dimuat ulang otomatis). Bila masih gagal, buka terminal baru atau restart ChatNUS. |
| Installer bash gagal di Windows (`unsupported platform: MINGW`) | Installer itu tidak mendukung Git Bash. Pasang WSL (`wsl --install`) atau pakai agent yang installernya npm/pip. |
| Skill Hub: *Batas API GitHub tercapai* | Tunggu semenit atau isi `GITHUB_TOKEN` di `.env`. |
| `npm run build:go` gagal | Go belum terpasang atau versi lama. ChatNUS tetap bisa dipakai tanpa sidecar. |
| Provider mengembalikan 401/403 | API key salah/kedaluwarsa. Key tersebut diistirahatkan sementara; perbaiki key di Endpoint & Key. |
| Perintah diblokir *mode aman* | Pola perintah terlihat merusak. Ubah perintahnya, atau (hati-hati) `IB_SAFE_MODE=0`. |
| Muse pool: `429 all_cooldown` | Semua akun Muse sedang diistirahatkan karena limit. Tunggu sesuai `Retry-After`, tambah akun lain, atau klik **Reset** di Plugin → Muse AI Pool. Cek log `[muse-pool]` untuk akun penyebabnya. |
| Muse pool: `Belum ada akun` / semua nonaktif | Tambahkan akun berisi session cookie atau auth token Muse lewat **Plugin → Muse AI Pool**, lalu pastikan statusnya aktif. |
| Alight Motion: AI memakai "mode lokal" | Belum ada combo ChatNUS yang bisa dipanggil atau key cadangan kosong. Buat combo di menu Combo, atau isi `ALIGHT_AI_KEY` / `OPENAI_API_KEY`. Editor tetap berjalan dengan perencana lokal. |
| Alight Motion: tombol Render gagal / hasil kosong | Browser tidak mendukung `MediaRecorder`/`captureStream` atau codec tidak tersedia. Gunakan Chrome/Edge/Firefox terbaru; hasil otomatis memakai WebM bila MP4 tidak didukung. |
| Alight Motion: engine Rust tidak terdeteksi | `cargo` belum ada atau biner belum dibangun. Jalankan `cargo build --release` di `alight-motion/native`; tanpa itu XML dibuat oleh engine TypeScript. |

## 13. Referensi API ringkas

Semua endpoint (kecuali halaman statis dan `/v1`) memakai header `Authorization: Bearer <TOKEN>`. `/v1/*` memakai API key `nus-...`.

| Area | Endpoint |
|---|---|
| Sistem | `GET /health`, `GET /api/env` |
| Console Log | `GET /logs?since=`, `GET /api/logs/stream` (SSE), `GET /api/logs/history`, `POST /logs/clear` |
| Terminal | `POST /exec/start`, `/exec/poll`, `/exec/cancel`, `/exec/input`, `/exec`, `/cwd`, `GET /jobs` |
| Endpoint & Key | `GET /api/gateway`, `PUT/DELETE /api/providers/:id`, `POST /api/apikeys`, `DELETE /api/apikeys/:id` |
| Combo | `PUT /api/combos`, `DELETE /api/combos/:nama` |
| Quota / token | `GET /api/quota`, `PUT /api/quota/limits/:provider`, `POST /api/quota/reset`, `GET /api/meter`, `GET /api/meter/stream` (SSE) |
| Token Saver | `GET/PUT /api/saver`, `POST /api/saver/preview` |
| Skill | `GET /api/skills`, `GET/PUT/DELETE /api/skills/:nama`, `POST /api/skills/:nama/run`, `/toggle`, `/install` |
| Skill Hub | `GET /api/hub/search`, `/api/hub/skills`, `POST /api/hub/install`, `GET /api/hub/updates`, `POST /api/hub/update/:nama` |
| MCP | `GET /api/hub/mcp/search`, `GET /api/hub/mcp`, `POST /api/hub/mcp/install`, `PUT/DELETE /api/hub/mcp/:nama` |
| AI Agent | `GET /api/agents`, `POST /api/agents/:id/install`, `GET/POST /api/agents/:id/config`, `GET /api/catalog`, `POST /api/provider-models` |
| Muse AI Pool | `GET/POST /api/muse/pool`, `DELETE /api/muse/pool/:id`, `POST /api/muse/pool/:id/reset`, `POST /api/muse/pool/:id/toggle`, `POST /api/muse/pool/reset-all`, `POST /api/muse/pool/export`, `POST /api/muse/pool/import` |
| Alight Motion | `GET /api/alight/status`, `POST /api/alight/bitrate`, `POST /api/alight/xml`, `POST /api/alight/ai` |
| Sidecar | `GET /api/sidecar` |
| Gateway | `GET /v1/models`, `POST /v1/chat/completions` (header opsional `x-mmuse-session` untuk konteks pool Muse) |
