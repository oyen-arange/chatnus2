// Membangun sidecar Go (jalur streaming + penghitung token) -> bin/nusproxy-<os>-<arch>
// Butuh Go 1.21+ (Termux: pkg install golang). Tanpa Go, ChatNUS tetap jalan lewat jalur Node.
const { spawnSync } = require('node:child_process');
const path = require('node:path');
const fs = require('node:fs');
const root = path.join(__dirname, '..');
const v = spawnSync('go', ['version'], { encoding: 'utf8' });
if (v.error || v.status !== 0) {
  console.error('Go tidak ditemukan. Pasang dari https://go.dev/dl/ (Termux: pkg install golang), lalu ulangi.');
  console.error('Tanpa Go, ChatNUS memakai jalur streaming Node (tidak ada yang rusak).');
  process.exit(1);
}
console.log(v.stdout.trim());
const os = process.platform === 'win32' ? 'windows' : process.platform;
const arch = process.arch === 'x64' ? 'amd64' : process.arch;
const out = path.join(root, 'bin', 'nusproxy-' + os + '-' + arch + (process.platform === 'win32' ? '.exe' : ''));
fs.mkdirSync(path.dirname(out), { recursive: true });
if (process.argv.includes('--test')) {
  const t = spawnSync('go', ['test', './...'], { cwd: path.join(root, 'sidecar'), stdio: 'inherit' });
  process.exit(t.status === null ? 1 : t.status);
}
const b = spawnSync('go', ['build', '-trimpath', '-ldflags', '-s -w', '-o', out, '.'], { cwd: path.join(root, 'sidecar'), stdio: 'inherit' });
if (b.status !== 0) { console.error('Build Go gagal (lihat pesan di atas). ChatNUS tetap bisa jalan tanpa sidecar.'); process.exit(1); }
console.log('Selesai: ' + out + '\nJalankan ulang "npm start"; log akan menampilkan "Sidecar streaming Go dijalankan".');
