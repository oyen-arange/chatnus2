package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// ---- Bentuk rencana dari Node (control plane) ----
type keyRef struct {
	Key string `json:"key"`
	Kid string `json:"kid"`
}
type target struct {
	Provider string   `json:"provider"`
	Model    string   `json:"model"`
	Base     string   `json:"base"`
	Keys     []keyRef `json:"keys"`
}
type plan struct {
	Status  int                        `json:"status"`
	Error   json.RawMessage            `json:"error"`
	Mode    string                     `json:"mode"` // relay | node
	Stream  bool                       `json:"stream"`
	PT      int                        `json:"pt"`
	Body    map[string]json.RawMessage `json:"body"`
	Targets []target                   `json:"targets"`
}
type usage struct {
	Provider    string `json:"provider"`
	Model       string `json:"model"`
	Kid         string `json:"kid"`
	PT          int    `json:"pt"`
	CT          int    `json:"ct"`
	OK          bool   `json:"ok"`
	Status      int    `json:"status"`
	MS          int64  `json:"ms"`
	TTFB        int64  `json:"ttfb"`
	CooldownSec int    `json:"cooldownSec"`
}

type chunk struct {
	Choices []struct {
		Delta struct {
			Content          string `json:"content"`
			ReasoningContent string `json:"reasoning_content"`
		} `json:"delta"`
	} `json:"choices"`
	Usage *struct {
		PromptTokens     int `json:"prompt_tokens"`
		CompletionTokens int `json:"completion_tokens"`
	} `json:"usage"`
}

type server struct {
	node   *url.URL
	token  string
	client *http.Client // ke provider AI
	ctl    *http.Client // ke Node (control plane)
	meter  *meter
	proxy  *httputil.ReverseProxy
}

func newServer(nodeURL, token string) (*server, error) {
	u, err := url.Parse(nodeURL)
	if err != nil {
		return nil, err
	}
	hdr := 300 * time.Second
	if v, err := strconv.Atoi(getenv("NUS_HEADER_TIMEOUT_SEC", "300")); err == nil && v > 0 {
		hdr = time.Duration(v) * time.Second
	}
	tr := &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          256,
		MaxIdleConnsPerHost:   64,
		IdleConnTimeout:       90 * time.Second,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: hdr,
		DisableCompression:    true, // jangan buffer gzip: potongan SSE harus langsung lewat
		DialContext:           (&net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
	}
	rp := httputil.NewSingleHostReverseProxy(u)
	rp.FlushInterval = -1 // teruskan segera
	orig := rp.Director
	rp.Director = func(r *http.Request) { orig(r); r.Host = u.Host }
	return &server{node: u, token: token, client: &http.Client{Transport: tr},
		ctl: &http.Client{Timeout: 10 * time.Second}, meter: newMeter(strings.TrimRight(nodeURL, "/"), token), proxy: rp}, nil
}

func getenv(k, d string) string {
	if v := strings.TrimSpace(osGetenv(k)); v != "" {
		return v
	}
	return d
}

func newID() string {
	b := make([]byte, 6)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func writeErr(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]any{"error": map[string]string{"message": msg}})
}

func cors(w http.ResponseWriter) {
	h := w.Header()
	h.Set("Access-Control-Allow-Origin", "*")
	h.Set("Access-Control-Allow-Headers", "Content-Type, Authorization")
	h.Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
	h.Set("Access-Control-Expose-Headers", "X-Nus-Model")
}

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true,"name":"nusproxy","version":"1.0.0"}`))
	})
	mux.HandleFunc("/v1/chat/completions", s.chat)
	mux.Handle("/", s.proxy) // selain jalur panas: teruskan ke Node apa adanya
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodOptions && strings.HasPrefix(r.URL.Path, "/v1/") {
			cors(w)
			w.WriteHeader(http.StatusNoContent)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func (s *server) getPlan(ctx context.Context, auth string, body []byte) (*plan, error) {
	b, err := json.Marshal(struct {
		Auth string          `json:"auth"`
		Body json.RawMessage `json:"body"`
	}{auth, json.RawMessage(body)})
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, "POST", s.node.String()+"/internal/plan", bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Nus-Internal", s.token)
	resp, err := s.ctl.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var p plan
	if err := json.NewDecoder(io.LimitReader(resp.Body, 64<<20)).Decode(&p); err != nil {
		return nil, err
	}
	return &p, nil
}

func (s *server) chat(w http.ResponseWriter, r *http.Request) {
	cors(w)
	if r.Method != http.MethodPost {
		writeErr(w, 404, "Endpoint tidak ada")
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, 32<<20))
	if err != nil {
		writeErr(w, 400, "Body tidak terbaca")
		return
	}
	p, err := s.getPlan(r.Context(), r.Header.Get("Authorization"), body)
	if err != nil {
		writeErr(w, 502, "Node tidak menjawab: "+err.Error())
		return
	}
	if p.Status != 0 && p.Status != 200 {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(p.Status)
		_, _ = w.Write(p.Error)
		return
	}
	if p.Mode == "node" { // fusion / agent CLI: logikanya ada di Node
		r.Body = io.NopCloser(bytes.NewReader(body))
		r.ContentLength = int64(len(body))
		s.proxy.ServeHTTP(w, r)
		return
	}
	s.relay(w, r, p)
}

type outcome int

const (
	delivered outcome = iota
	tryNextKey
	tryNextTarget
)

func (s *server) relay(w http.ResponseWriter, r *http.Request, p *plan) {
	id := newID()
	last := "tidak ada target"
	for _, t := range p.Targets {
		for _, k := range t.Keys {
			oc, msg := s.attempt(r.Context(), w, p, t, k, id)
			if oc == delivered {
				return
			}
			last = t.Provider + "/" + t.Model + " → " + msg
			if oc == tryNextTarget {
				break
			}
		}
	}
	writeErr(w, 502, "Semua target gagal: "+last)
}

func rawString(s string) json.RawMessage { b, _ := json.Marshal(s); return b }

func (s *server) post(path string, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		return
	}
	req, err := http.NewRequest("POST", s.node.String()+path, bytes.NewReader(b))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Nus-Internal", s.token)
	if resp, err := s.ctl.Do(req); err == nil {
		resp.Body.Close()
	}
}

func (s *server) attempt(ctx context.Context, w http.ResponseWriter, p *plan, t target, k keyRef, id string) (outcome, string) {
	payload := make(map[string]json.RawMessage, len(p.Body)+2)
	for kk, vv := range p.Body {
		payload[kk] = vv
	}
	payload["model"] = rawString(t.Model)
	if p.Stream {
		payload["stream"] = json.RawMessage("true")
		if _, has := payload["stream_options"]; !has {
			payload["stream_options"] = json.RawMessage(`{"include_usage":true}`)
		}
	} else {
		payload["stream"] = json.RawMessage("false")
	}
	for pass := 0; pass < 2; pass++ {
		b, err := json.Marshal(payload)
		if err != nil {
			return tryNextTarget, err.Error()
		}
		req, err := http.NewRequestWithContext(ctx, "POST", strings.TrimRight(t.Base, "/")+"/chat/completions", bytes.NewReader(b))
		if err != nil {
			return tryNextTarget, err.Error()
		}
		req.Header.Set("Content-Type", "application/json")
		if k.Key != "" && k.Key != "local" {
			req.Header.Set("Authorization", "Bearer "+k.Key)
		}
		if p.Stream {
			req.Header.Set("Accept", "text/event-stream")
		}
		t0 := time.Now()
		resp, err := s.client.Do(req)
		if err != nil {
			go s.post("/internal/usage", usage{Provider: t.Provider, Model: t.Model, Kid: k.Kid, OK: false, MS: time.Since(t0).Milliseconds()})
			return tryNextTarget, err.Error()
		}
		if resp.StatusCode >= 400 {
			eb, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
			resp.Body.Close()
			msg := fmt.Sprintf("%d %s", resp.StatusCode, strings.TrimSpace(string(eb)))
			// sebagian provider menolak stream_options: ulangi tanpa itu
			if pass == 0 && p.Stream && (resp.StatusCode == 400 || resp.StatusCode == 422) && strings.Contains(string(eb), "stream_options") {
				delete(payload, "stream_options")
				continue
			}
			cd := 0
			switch resp.StatusCode {
			case 401, 402:
				cd = 600
			case 403:
				cd = 120
			case 429:
				cd = 60
				if ra, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && ra > 0 {
					cd = ra
				}
			}
			go s.post("/internal/usage", usage{Provider: t.Provider, Model: t.Model, Kid: k.Kid, OK: false, Status: resp.StatusCode, MS: time.Since(t0).Milliseconds(), CooldownSec: cd})
			if cd > 0 {
				return tryNextKey, msg
			}
			return tryNextTarget, msg
		}
		s.deliver(w, resp, p, t, k, id, t0)
		return delivered, ""
	}
	return tryNextTarget, "stream_options ditolak"
}

// scanLines membaca baris SSE lengkap dari data, menghitung token isi, dan mengembalikan sisa tanpa newline.
func scanLines(data []byte, tc *tokCounter, upt, uct *int) []byte {
	for {
		i := bytes.IndexByte(data, '\n')
		if i < 0 {
			break
		}
		line := bytes.TrimSpace(data[:i])
		data = data[i+1:]
		if !bytes.HasPrefix(line, []byte("data:")) {
			continue
		}
		js := bytes.TrimSpace(line[5:])
		if len(js) == 0 || string(js) == "[DONE]" {
			continue
		}
		var ch chunk
		if json.Unmarshal(js, &ch) != nil {
			continue
		}
		for _, c := range ch.Choices {
			tc.add(c.Delta.Content)
			tc.add(c.Delta.ReasoningContent)
		}
		if ch.Usage != nil {
			*upt, *uct = ch.Usage.PromptTokens, ch.Usage.CompletionTokens
		}
	}
	return data
}

func (s *server) deliver(w http.ResponseWriter, resp *http.Response, p *plan, t target, k keyRef, id string, t0 time.Time) {
	defer resp.Body.Close()
	s.meter.start(&live{ID: id, Model: t.Model, Provider: t.Provider, PT: p.PT})
	h := w.Header()
	h.Set("X-Nus-Model", t.Provider+"/"+t.Model)
	if !p.Stream {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
		var j struct {
			Usage struct {
				PromptTokens     int `json:"prompt_tokens"`
				CompletionTokens int `json:"completion_tokens"`
			} `json:"usage"`
		}
		_ = json.Unmarshal(b, &j)
		pt, ct := j.Usage.PromptTokens, j.Usage.CompletionTokens
		if pt == 0 {
			pt = p.PT
		}
		if ct == 0 {
			var tc tokCounter
			tc.add(string(b))
			ct = tc.total()
		}
		ctype := resp.Header.Get("Content-Type")
		if ctype == "" {
			ctype = "application/json"
		}
		h.Set("Content-Type", ctype)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(b)
		s.meter.finish(id, pt, ct, "done")
		go s.post("/internal/usage", usage{Provider: t.Provider, Model: t.Model, Kid: k.Kid, PT: pt, CT: ct, OK: true, Status: 200, MS: time.Since(t0).Milliseconds()})
		return
	}
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-cache")
	h.Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	fl, _ := w.(http.Flusher)
	if fl != nil {
		fl.Flush()
	}
	buf := make([]byte, 16<<10)
	var carry []byte
	tc := &tokCounter{}
	upt, uct := 0, 0
	var ttfb time.Duration
	first, aborted := true, false
	for {
		n, err := resp.Body.Read(buf)
		if n > 0 {
			if first {
				ttfb = time.Since(t0)
				first = false
			}
			if _, werr := w.Write(buf[:n]); werr != nil { // klien putus: hentikan, bebaskan koneksi
				aborted = true
				break
			}
			if fl != nil {
				fl.Flush()
			}
			carry = append(carry, buf[:n]...)
			carry = scanLines(carry, tc, &upt, &uct)
			if len(carry) > 1<<20 {
				carry = nil
			}
			s.meter.tick(id, tc.total())
		}
		if err != nil {
			break
		}
	}
	pt, ct := upt, uct
	if pt == 0 {
		pt = p.PT
	}
	if ct == 0 {
		ct = tc.total()
	}
	state := "done"
	if aborted {
		state = "err"
	}
	s.meter.finish(id, pt, ct, state)
	go s.post("/internal/usage", usage{Provider: t.Provider, Model: t.Model, Kid: k.Kid, PT: pt, CT: ct, OK: !aborted, Status: 200, MS: time.Since(t0).Milliseconds(), TTFB: ttfb.Milliseconds()})
}
