// Contoh eksekusi skill: hitung baris/kata dari SKILL_INPUT (atau argumen) dan cetak ringkasan.
const text = process.env.SKILL_INPUT || process.argv.slice(2).join(' ');
const lines = text ? text.split(/\r?\n/).length : 0;
const words = (text.match(/\S+/g) || []).length;
console.log(JSON.stringify({ lines, words, chars: text.length }));
