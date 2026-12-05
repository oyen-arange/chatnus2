package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"sync"
	"time"
)

// live = satu permintaan yang sedang berjalan (dikirim ke Node tiap ~300 ms untuk tampilan realtime).
type live struct {
	ID       string  `json:"id"`
	Model    string  `json:"model"`
	Provider string  `json:"provider"`
	State    string  `json:"state"` // run | done | err
	PT       int     `json:"pt"`
	CT       int     `json:"ct"`
	TPS      float64 `json:"tps"`
	T0       int64   `json:"t0"`
	Src      string  `json:"src"`
}

type meter struct {
	mu     sync.Mutex
	items  map[string]*live
	dirty  map[string]bool
	node   string
	token  string
	client *http.Client
}

func newMeter(node, token string) *meter {
	return &meter{items: map[string]*live{}, dirty: map[string]bool{}, node: node, token: token,
		client: &http.Client{Timeout: 3 * time.Second}}
}

func (m *meter) start(l *live) {
	m.mu.Lock()
	l.Src = "go"
	l.State = "run"
	l.T0 = time.Now().UnixMilli()
	m.items[l.ID] = l
	m.dirty[l.ID] = true
	m.mu.Unlock()
}

func (m *meter) tick(id string, ct int) {
	m.mu.Lock()
	if l, ok := m.items[id]; ok {
		l.CT = ct
		if dt := float64(time.Now().UnixMilli()-l.T0) / 1000; dt > 0 {
			l.TPS = float64(ct) / dt
		}
		m.dirty[id] = true
	}
	m.mu.Unlock()
}

func (m *meter) finish(id string, pt, ct int, state string) {
	m.mu.Lock()
	if l, ok := m.items[id]; ok {
		l.PT, l.CT, l.State = pt, ct, state
		if dt := float64(time.Now().UnixMilli()-l.T0) / 1000; dt > 0 {
			l.TPS = float64(ct) / dt
		}
		m.dirty[id] = true
	}
	m.mu.Unlock()
}

// run mengirim perubahan ke Node tiap 300 ms; permintaan selesai dihapus setelah terkirim.
func (m *meter) run(stop <-chan struct{}) {
	t := time.NewTicker(300 * time.Millisecond)
	defer t.Stop()
	for {
		select {
		case <-stop:
			return
		case <-t.C:
			m.mu.Lock()
			var out []live
			for id := range m.dirty {
				if l, ok := m.items[id]; ok {
					out = append(out, *l)
					if l.State != "run" {
						delete(m.items, id)
					}
				}
			}
			m.dirty = map[string]bool{}
			m.mu.Unlock()
			if len(out) > 0 {
				m.post(out)
			}
		}
	}
}

func (m *meter) post(ev []live) {
	b, err := json.Marshal(map[string]any{"events": ev})
	if err != nil {
		return
	}
	req, err := http.NewRequest("POST", m.node+"/internal/meter", bytes.NewReader(b))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Nus-Internal", m.token)
	if resp, err := m.client.Do(req); err == nil {
		resp.Body.Close()
	}
}
