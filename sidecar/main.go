// nusproxy: jalur panas streaming (SSE) + penghitung token realtime untuk ChatNUS.
// Hanya pustaka standar Go. Node tetap pusat kontrol (kunci, combo, kuota); program ini
// hanya memegang koneksi ke provider dan meneruskan potongan teks tanpa buffering.
package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func osGetenv(k string) string { return os.Getenv(k) }

func main() {
	listen := getenv("NUS_LISTEN", "127.0.0.1:8788")
	node := getenv("NUS_NODE", "http://127.0.0.1:8787")
	token := getenv("NUS_INTERNAL", "")
	if token == "" {
		log.Fatal("NUS_INTERNAL kosong: jalankan lewat ChatNUS (npm start)")
	}
	s, err := newServer(node, token)
	if err != nil {
		log.Fatal(err)
	}
	stop := make(chan struct{})
	go s.meter.run(stop)
	srv := &http.Server{Addr: listen, Handler: s.handler(), ReadHeaderTimeout: 10 * time.Second}
	go func() {
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
		<-sig
		close(stop)
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
	}()
	log.Printf("nusproxy aktif di http://%s (control plane: %s)", listen, node)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
}
