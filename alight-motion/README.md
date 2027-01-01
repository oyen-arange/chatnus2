# Alight Motion (ChatNUS) — Editor Video & Foto bertenaga AI

Plugin editor bergaya **Alight Motion** yang dibuka dari halaman **Plugin** di ChatNUS. Semua proses edit
(perintah AI, operasi yang diterapkan, render, konversi XML) tampil di **log AI** yang terlihat langsung.

```
Plugin  →  Alight Motion  →  editor layar penuh (iframe)
```

## Isi folder

| Path | Bahasa | Fungsi |
|---|---|---|
| `public/alight-motion/` | HTML / CSS / JS (ES modules) | Aplikasi editor: kanvas, timeline multi-track, panel properti, efek, keyframe, panel AI, render, hasil, XML |
| `public/alight-motion/nus-bridge.js` | JS | Pembuka overlay editor dari halaman utama + manajer **Muse AI Pool** |
| `alight-motion/native/` | Rust (`serde_json`) | Engine opsional: hitung bitrate preset 5MB & bangun XML proyek (biner `alight-motion-native`) |
| `alight-motion/ts/client.ts` | TypeScript | Klien bertipe untuk endpoint `/api/alight/*` (tanpa dependensi) |
| `src/alightxml.ts` | TypeScript | Pembangun XML + preset 5MB/1080p/720p/TikTok/square (fallback & acuan yang sama dengan Rust) |
| `src/alightnative.ts` | TypeScript | Pemanggil biner Rust native (timeout 8 dtk, gagal = diam-diam pakai TypeScript) |

## Fitur editor

- **Impor media:** video, foto, audio (tombol *Impor* atau tarik-lepas ke jendela). Proyek JSON `.alight.json` juga bisa dimuat dengan cara yang sama.
- **Kanvas 9:16 / 1:1 / 16:9:** drag untuk memindahkan layer, tarik sudut untuk skala (proporsi tetap), tarik putaran untuk rotasi.
- **Timeline:** beberapa track, geser (trim) ujung layer, ganti kecepatan video, kontrol volume, zoom waktu.
- **Layer teks, bentuk, emoji, judul siap pakai** dengan font, warna, garis tepi, latar kotak, perataan.
- **Efek & animasi:** vignette, grain, blur, glow, chromatic, shake, zoom pulse, flash, dst. Animasi masuk/keluar (`fadeIn`, `popIn`, `slideUp`, `pulse`, ...), filter (brightness, contrast, saturation, blur, hue, sepia) dengan **keyframe**.
- **AI edit + log terlihat:**
  - Panel **AI** menerima instruksi bebas (atau chip contoh) lalu mengirim ringkasan proyek + instruksi ke `POST /api/alight/ai` (combo ChatNUS yang aktif; cadangan `ALIGHT_AI_KEY` / `OPENAI_API_KEY` + `ALIGHT_AI_BASE` / `ALIGHT_AI_MODEL`).
  - AI mengembalikan rencana operasi JSON: `add_text`, `add_shape`, `add_effect`, `remove_effect`, `add_animation`, `update_layer`, `set_filter`, `add_keyframes`, `clear_keyframes`, `set_speed`, `set_audio`, `remove_layer`, `set_project`.
  - Setiap langkah tercatat di log: permintaan, pembacaan proyek, panggilan AI, penguraian rencana, tiap operasi (berhasil/dilewati), dan XML yang diperbarui.
  - Tanpa koneksi AI, editor memakai **perencana lokal deterministik** (`heuristicPlan`) yang mengenali kata kunci (sinematik, cerah, retro, judul, zoom, getar, lambat, dll.) dan tetap menulis log.
- **Render video:** dirender real-time di browser (Canvas 2D + `captureStream` + `MediaRecorder`; audio layer lewat `MediaStreamDestination`). Container MP4/WebM mengikuti dukungan browser.
- **Preset 5MB:** bitrate video dihitung dari durasi agar ukuran hasil mendekati ≤ 5 MB (`computeBitrate(duration, 5MB, 96 kbps audio, overhead 0,88)`), tampil di panel Hasil.
- **Konversi XML preset + salin otomatis:** setelah render selesai, editor langsung membuat XML preset 5MB (`POST /api/alight/xml`), menyalinnya ke clipboard (best-effort), dan menampilkan pratinjau XML yang bisa disalin/diunduh manual. Tombol **XML 5MB** juga tersedia tanpa render.
- **Simpan / muat proyek:** `*.alight.json`.

## Konversi ke preset XML

1. Klik **▶ Render** (atau **Konversi XML** / **XML 5MB** di panel Hasil).
2. Server memilih engine:
   - **Rust native** bila biner `alight-motion/native/target/release/alight-motion-native(.exe)` (atau `debug/`, atau `alight-motion/native/bin/`) ada;
   - selain itu **TypeScript** (`src/alightxml.ts`).
3. Bila server tidak bisa dihubungi, editor memakai pembangun XML lokal di browser (`buildXmlLocal` di `renderer.js`).
4. XML memuat `chatnus-alight-xml` + preset (`5mb`): metadata proyek, target bitrate, layer, keyframe, dan efek. Salin dari kotak pratinjau atau klik **Unduh XML**.

### Membangun engine Rust (opsional)

Butuh [Rust toolchain](https://rustup.rs) (`cargo`). Tanpa Rust pun semua fitur tetap jalan memakai TypeScript.

```bash
cd alight-motion/native
cargo build --release
# hasil: target/release/alight-motion-native(.exe)
# cek: /api/alight/status → native.available = true
```

Pemakaian langsung:

```bash
echo '{"durationSec":30,"targetSizeMB":5}' | alight-motion-native bitrate
echo '{"project":{...},"preset":"5mb"}'      | alight-motion-native xml --preset 5mb
```

## Endpoint backend

Semua memerlukan `Authorization: Bearer <TOKEN>` (halaman lokal mendapatkannya otomatis).

| Endpoint | Keterangan |
|---|---|
| `GET /api/alight/status` | Preset yang tersedia, status engine Rust native, daftar combo |
| `POST /api/alight/bitrate` | `{duration, targetSizeMB?, audioKbps?, overhead?}` → rincian bitrate |
| `POST /api/alight/xml` | `{project, preset}` → `{ok, xml, filename, preset, bitrate, stats, engine}` |
| `POST /api/alight/ai` | `{messages, model?, maxTokens?}` → `{ok, text, provider, model}` (502 + `{error}` bila tidak ada combo/key) |

Contoh `curl`:

```bash
curl -X POST http://localhost:8787/api/alight/xml \
  -H "Authorization: Bearer <TOKEN>" -H "Content-Type: application/json" \
  -d '{"preset":"5mb","project":{"name":"Demo","width":1080,"height":1920,"fps":30,"duration":12,"layers":[{"id":"t1","type":"text","text":"Halo","start":0,"end":3}]}}'
```

## Konfigurasi AI (opsional)

`POST /api/alight/ai` memakai `askChat()` di gateway:

1. Combo pertama / combo terpilih yang punya model teks dan bisa dipanggil.
2. Bila tidak ada combo yang berhasil, cadangan dari `.env`:
   - `ALIGHT_AI_KEY` (atau `OPENAI_API_KEY`)
   - `ALIGHT_AI_BASE` (bawaan `https://api.openai.com/v1`)
   - `ALIGHT_AI_MODEL` (bawaan `gpt-4o-mini`)

Tanpa keduanya, editor otomatis beralih ke perencana lokal dan mencatatnya di log.

## Keamanan & catatan

- Editor berjalan di browser; media **tidak diunggah** ke server — hanya ringkasan proyek (JSON kecil) yang dikirim ke AI.
- Overlay dibuka lewat `window.NUSAlight.open()` (iframe same-origin `/alight-motion/index.html`); token dikirim lewat `postMessage` setelah handshake `nus-alight-ready`.
- Render real-time membutuhkan browser dengan `MediaRecorder` + `HTMLCanvasElement.captureStream` (Chrome/Edge/Firefox terbaru). Hasil MP4 bergantung pada dukungan codec browser; bila tidak ada, otomatis memakai WebM.
- Di perangkat mobile/Termux, editor tetap bisa dibuka dari browser HP; render sesuai kemampuan browser tersebut.
