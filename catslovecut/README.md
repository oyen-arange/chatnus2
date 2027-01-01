# CatsLoveCut

CatsLoveCut adalah editor motion graphics untuk Android, iOS, Mac, dan Windows.
Aplikasi ini membuka project Alight Motion (XML dan `.amproj`), mengeditnya di
timeline yang sama, dan menyimpannya kembali dalam format yang bisa dibuka
Alight Motion.

CatsLoveCut adalah versi modifikasi (rebrand) dari
[Motive](https://github.com/coflyn/Motive) karya coflyn, dengan nama aplikasi,
ikon, dan logo baru. Proyek ini bukan produk resmi dan tidak berafiliasi dengan
Alight Creative (pembuat Alight Motion).

Versi: 0.1.1. Masih ada kemungkinan bug; simpan backup project penting
(Settings > Backup & Restore).

## Fitur

- Impor project dari file atau tautan share, lalu edit layer, keyframe, efek,
  teks, bentuk, dan audio.
- Ekspor MP4 (H.264 atau H.265), GIF, image sequence, satu frame PNG, XML, dan
  paket `.amproj`.
- Riwayat versi tiap project dan backup semua project ke satu ZIP.
- Layar utama tersedia dalam bahasa Inggris atau Indonesia. Editor berbahasa
  Inggris.

## Menjalankan di Windows

Build rilis Windows ada di
`C:\Users\AGUNG DWI PURNOMO\ReleaseCatsLoveCut\`
(yaitu `CatsLoveCut.exe` bersama `data\`, `am_core.dll`, dan `am_render.dll`).
Anda bisa menjalankannya langsung dari folder itu tanpa mengunduh installer.

## Build

UI ditulis dengan Flutter (`app/`). Format project ada di `core/` dan renderer
di `render/`, keduanya Rust. Skrip build ada di `tools/`, masing-masing dengan
kebutuhan di bagian atasnya. Aset efek dan bentuk Alight Motion tidak ikut di
repositori ini; unduh dari release `build-assets` di repo Motive.

Di Windows (tanpa JDK/Android Studio):

1. Pasang Visual Studio Build Tools 2022 dengan workload "Desktop development
   with C++" (atau jalankan `tools\setup_windows.ps1`).
2. Pasang GitHub CLI lalu jalankan `bash tools/fetch_assets.sh` (atau ekstrak
   `am-assets.tar.gz` ke `app/assets`).
3. Jalankan `powershell -ExecutionPolicy Bypass -File tools\build_windows.ps1`.

## Lisensi

Kode berasal dari Motive, Copyright (C) 2026 coflyn, di bawah
[GNU General Public License, version 3](LICENSE). Anda boleh memakai, mengubah,
dan membagikannya; jika membagikan versi yang diubah, sertakan juga kode
sumbernya dengan lisensi yang sama.

File efek dan bentuk Alight Motion bukan bagian dari repositori ini dan tidak
tercakup lisensi tersebut.
