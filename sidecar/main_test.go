package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestTokCounterContinuity(t *testing.T) {
	var a, b tokCounter
	a.add("hel")
	a.add("lo wor")
	a.add("ld!")
	b.add("hello world!")
	if a.total() != b.total() {
		t.Fatalf("hitungan terpotong berbeda: %d vs %d", a.total(), b.total())
	}
	var c tokCounter
	c.add("你好")
	if c.total() != 2 {
		t.Fatalf("CJK harus 1 token/karakter, dapat %d", c.total())
	}
}

func TestScanLinesUsageAndPartial(t *testing.T) {
	var tc tokCounter
	pt, ct := 0, 0
	data := []byte("data: {\"choices\":[{\"delta\":{\"content\":\"halo\"}}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":7,\"completion_tokens\":3}}\n\ndata: {\"cho")
	rest := scanLines(data, &tc, &pt, &ct)
	if pt != 7 || ct != 3 {
		t.Fatalf("usage salah: %d/%d", pt, ct)
	}
	if string(rest) != "data: {\"cho" {
		t.Fatalf("sisa baris salah: %q", rest)
	}
	if tc.total() < 1 {
		t.Fatal("token isi tidak terhitung")
	}
}

func TestRelayStreaming(t *testing.T) {
	// penyedia AI palsu: dua potongan lalu usage
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sk-test" {
			http.Error(w, "no", 401)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		fl := w.(http.Flusher)
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"halo \"}}]}\n\n")
		fl.Flush()
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"dunia\"}}]}\n\n")
		fl.Flush()
		fmt.Fprint(w, "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":11,\"completion_tokens\":4}}\n\ndata: [DONE]\n\n")
		fl.Flush()
	}))
	defer up.Close()

	var mu sync.Mutex
	var got usage
	node := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Nus-Internal") != "rahasia" {
			http.Error(w, "forbidden", 403)
			return
		}
		switch r.URL.Path {
		case "/internal/plan":
			p := plan{Mode: "relay", Stream: true, PT: 5, Body: map[string]json.RawMessage{"messages": json.RawMessage(`[{"role":"user","content":"hai"}]`)},
				Targets: []target{{Provider: "mock", Model: "m1", Base: up.URL, Keys: []keyRef{{Key: "sk-salah", Kid: "k0"}, {Key: "sk-test", Kid: "k1"}}}}}
			_ = json.NewEncoder(w).Encode(p)
		case "/internal/usage":
			var u usage
			_ = json.NewDecoder(r.Body).Decode(&u)
			mu.Lock()
			if u.OK {
				got = u
			}
			mu.Unlock()
		}
	}))
	defer node.Close()

	s, err := newServer(node.URL, "rahasia")
	if err != nil {
		t.Fatal(err)
	}
	front := httptest.NewServer(s.handler())
	defer front.Close()

	resp, err := http.Post(front.URL+"/v1/chat/completions", "application/json", strings.NewReader(`{"model":"demo","stream":true}`))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(b), "halo ") || !strings.Contains(string(b), "[DONE]") {
		t.Fatalf("respons stream salah (%d): %s", resp.StatusCode, b)
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		mu.Lock()
		ok := got.PT == 11 && got.CT == 4 && got.Kid == "k1"
		mu.Unlock()
		if ok {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	mu.Lock()
	defer mu.Unlock()
	t.Fatalf("usage tidak sampai/keliru: %+v (key pertama salah harus dilewati, key k1 dipakai)", got)
}
