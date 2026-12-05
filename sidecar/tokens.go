package main

import "unicode"

// tokCounter memperkirakan jumlah token secara bertahap (streaming) tanpa tokenizer penuh:
// kata/angka ≈ 1 token per 4 karakter, tanda baca dan aksara CJK ≈ 1 token per karakter.
// Hasilnya estimasi; jika provider mengirim angka `usage`, angka itu yang dipakai.
type tokCounter struct {
	n   int // token yang sudah pasti
	run int // panjang kata yang sedang berjalan (bisa terpotong antar potongan stream)
}

func isCJK(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) ||
		unicode.Is(unicode.Katakana, r) || unicode.Is(unicode.Hangul, r)
}

func (t *tokCounter) flush() {
	if t.run > 0 {
		t.n += (t.run + 3) / 4
		t.run = 0
	}
}

func (t *tokCounter) add(s string) {
	for _, r := range s {
		switch {
		case isCJK(r):
			t.flush()
			t.n++
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			t.run++
		case unicode.IsSpace(r):
			t.flush()
		default:
			t.flush()
			t.n++
		}
	}
}

func (t *tokCounter) total() int { return t.n + (t.run+3)/4 }
