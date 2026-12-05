#!/usr/bin/env node
const { spawn } = require('node:child_process');
const path = require('node:path');

const serverPath = path.resolve(__dirname, '../dist/server.js');
const child = spawn(process.execPath, [serverPath], {
  stdio: 'inherit',
  windowsHide: false,
});

child.on('exit', (code) => {
  process.exit(code ?? 0);
});
