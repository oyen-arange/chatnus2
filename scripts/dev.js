// Mode pengembangan lintas-platform: kompilasi ulang otomatis + restart server saat file berubah.
const { spawn } = require('node:child_process');
const path = require('node:path');
const tsc = require.resolve('typescript/bin/tsc');
const run = (cmd, args) => spawn(cmd, args, { stdio: 'inherit', cwd: path.join(__dirname, '..') });
const first = spawn(process.execPath, [tsc, '-p', 'tsconfig.json'], { stdio: 'inherit', cwd: path.join(__dirname, '..') });
first.on('close', () => {
  run(process.execPath, [tsc, '-p', 'tsconfig.json', '--watch', '--preserveWatchOutput']);
  run(process.execPath, ['--watch', 'dist/server.js']);
});
