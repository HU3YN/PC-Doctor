package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"mime/multipart"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

// Config comes from environment variables; see README.md.
type Config struct {
	Addr           string
	SpoolDir       string // shared with the worker
	MaxUploadMB    int64
	MaxUnpackedMB  int64
	UploadsPerHour int64
	TrustProxy     bool
	// How many uploads are checked at once. Each holds its compressed bytes
	// in memory (up to MaxUploadMB), so this bounds the service's memory.
	MaxParallel int64
}

type Server struct {
	config  Config
	queue   Queue
	metrics *metrics
	slots   chan struct{}
}

type metrics struct {
	registry *prometheus.Registry
	uploads  *prometheus.CounterVec
	bytes    prometheus.Histogram
	seconds  prometheus.Histogram
}

func newMetrics(depth func() float64) *metrics {
	m := &metrics{
		registry: prometheus.NewRegistry(),
		uploads: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "pcdoctor_upload_requests_total",
			Help: "Uploads received, by outcome (accepted, rejected, too_large, rate_limited, error).",
		}, []string{"outcome"}),
		bytes: prometheus.NewHistogram(prometheus.HistogramOpts{
			Name:    "pcdoctor_upload_bytes",
			Help:    "Size of accepted uploads.",
			Buckets: prometheus.ExponentialBuckets(16*1024, 4, 8),
		}),
		seconds: prometheus.NewHistogram(prometheus.HistogramOpts{
			Name:    "pcdoctor_upload_seconds",
			Help:    "Time to read, check, store and queue one upload.",
			Buckets: prometheus.DefBuckets,
		}),
	}
	m.registry.MustRegister(m.uploads, m.bytes, m.seconds,
		prometheus.NewGaugeFunc(prometheus.GaugeOpts{
			Name: "pcdoctor_queue_depth",
			Help: "Jobs waiting for a worker.",
		}, depth))
	return m
}

func NewServer(config Config, queue Queue) *Server {
	parallel := config.MaxParallel
	if parallel <= 0 {
		parallel = 2
	}
	s := &Server{config: config, queue: queue, slots: make(chan struct{}, parallel)}
	s.metrics = newMetrics(func() float64 {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		depth, err := queue.Depth(ctx)
		if err != nil {
			return -1
		}
		return float64(depth)
	})
	return s
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /upload", s.upload)
	mux.HandleFunc("GET /jobs/{id}", s.job)
	mux.HandleFunc("GET /healthz", s.health)
	mux.Handle("GET /metrics", promhttp.HandlerFor(s.metrics.registry, promhttp.HandlerOpts{}))
	return mux
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(body)
}

func fail(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"detail": message})
}

func randomToken(bytes int) string {
	raw := make([]byte, bytes)
	if _, err := rand.Read(raw); err != nil {
		panic(err) // no randomness: nothing safe can be done
	}
	return base64.RawURLEncoding.EncodeToString(raw)
}

func (s *Server) clientKey(r *http.Request) string {
	if s.config.TrustProxy {
		if forwarded := r.Header.Get("X-Forwarded-For"); forwarded != "" {
			parts := strings.Split(forwarded, ",")
			return rateLimitAddress(strings.TrimSpace(parts[len(parts)-1])) // the entry our own proxy added
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return rateLimitAddress(r.RemoteAddr)
	}
	return rateLimitAddress(host)
}

// rateLimitAddress is the part of an address that names one caller. An IPv6
// connection is handed a whole /64, so single IPv6 addresses would let one
// caller pick a fresh one for every upload. Same rule as deps.rate_limit_address.
func rateLimitAddress(address string) string {
	parsed, err := netip.ParseAddr(address)
	if err != nil {
		return address
	}
	parsed = parsed.Unmap().WithZone("")
	if parsed.Is4() {
		return parsed.String()
	}
	prefix, _ := parsed.Prefix(64)
	return prefix.String()
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	if err := s.queue.Ping(r.Context()); err != nil {
		fail(w, http.StatusServiceUnavailable, "The queue cannot be reached.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *Server) job(w http.ResponseWriter, r *http.Request) {
	state, err := s.queue.State(r.Context(), r.PathValue("id"))
	if errors.Is(err, errNoJob) {
		fail(w, http.StatusNotFound, "No such upload (results are kept for a day).")
		return
	}
	if err != nil {
		fail(w, http.StatusServiceUnavailable, "The queue cannot be reached.")
		return
	}
	writeJSON(w, http.StatusOK, state)
}

func (s *Server) upload(w http.ResponseWriter, r *http.Request) {
	started := time.Now()
	outcome := "error"
	defer func() {
		s.metrics.uploads.WithLabelValues(outcome).Inc()
		s.metrics.seconds.Observe(time.Since(started).Seconds())
	}()

	allowed, err := s.queue.Allow(r.Context(), "pcdoctor:uploads:"+s.clientKey(r), s.config.UploadsPerHour, time.Hour)
	if err != nil {
		fail(w, http.StatusServiceUnavailable, "The queue cannot be reached. Try again shortly.")
		return
	}
	if !allowed {
		outcome = "rate_limited"
		fail(w, http.StatusTooManyRequests, "Too many uploads from here. Try again in an hour.")
		return
	}

	limit := s.config.MaxUploadMB * 1024 * 1024
	// The whole request may be a little larger than the file (form overhead).
	r.Body = http.MaxBytesReader(w, r.Body, limit+1024*1024)
	// Keep at most 1 MB of the form in memory; the rest of the file is
	// spooled to a temporary file (the pod's /tmp), which Go removes when the
	// request ends. The default, 32 MB, kept whole mid-sized uploads in memory
	// while they waited for a slot.
	err = r.ParseMultipartForm(1 << 20)
	var file multipart.File
	var header *multipart.FileHeader
	if err == nil {
		file, header, err = r.FormFile("file")
	}
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			outcome = "too_large"
			fail(w, http.StatusRequestEntityTooLarge, "The file is larger than the upload limit.")
			return
		}
		outcome = "rejected"
		fail(w, http.StatusBadRequest, `Send the run as a form file named "file".`)
		return
	}
	defer file.Close()
	if header.Size > limit {
		outcome = "too_large"
		fail(w, http.StatusRequestEntityTooLarge, "The file is larger than the upload limit.")
		return
	}

	// Wait for a free slot: each upload being checked writes a new zip and
	// uses CPU, so a burst of large uploads queues here.
	select {
	case s.slots <- struct{}{}:
		defer func() { <-s.slots }()
	case <-r.Context().Done():
		return
	}
	// The name is ours, never the uploader's. The cleaned zip goes straight to
	// a hidden spool file and is hashed on the way, so it is never held in
	// memory beside the upload.
	id := randomToken(16)
	name := id + ".zip"
	temp, err := os.CreateTemp(s.config.SpoolDir, ".incoming-*")
	if err != nil {
		slog.Error("store upload", "error", err)
		fail(w, http.StatusInternalServerError, "The upload could not be stored.")
		return
	}
	defer os.Remove(temp.Name()) // a no-op once renamed
	hasher := sha256.New()
	counter := &countingWriter{}
	// The form file is read where it lies: parts over 32 MB are already on
	// disk (in /tmp), smaller ones in memory; it is never copied whole.
	_, err = CleanRunTo(io.MultiWriter(temp, hasher, counter), file, header.Size, s.config.MaxUnpackedMB*1024*1024)
	closeErr := temp.Close()
	var uploadError *UploadError
	if errors.As(err, &uploadError) {
		outcome = "rejected"
		fail(w, http.StatusBadRequest, uploadError.Message)
		return
	}
	if err != nil {
		slog.Error("clean run", "error", err)
		fail(w, http.StatusInternalServerError, "The upload could not be processed.")
		return
	}
	if closeErr != nil {
		slog.Error("store upload", "error", closeErr)
		fail(w, http.StatusInternalServerError, "The upload could not be stored.")
		return
	}
	if err := os.Rename(temp.Name(), filepath.Join(s.config.SpoolDir, name)); err != nil {
		slog.Error("store upload", "error", err)
		fail(w, http.StatusInternalServerError, "The upload could not be stored.")
		return
	}
	shareKey := randomToken(32)
	shareHash := sha256.Sum256([]byte(shareKey))
	fileHash := hasher.Sum(nil)
	label := strings.TrimSpace(r.FormValue("label"))
	if len(label) > 200 {
		label = label[:200]
	}
	job := Job{
		ID:        id,
		File:      name,
		Label:     label,
		ShareHash: hex.EncodeToString(shareHash[:]),
		SHA256:    hex.EncodeToString(fileHash[:]),
		QueuedAt:  time.Now().UTC().Format(time.RFC3339Nano),
	}
	if err := s.queue.Enqueue(r.Context(), job); err != nil {
		os.Remove(filepath.Join(s.config.SpoolDir, name)) // no job, so no orphan file
		fail(w, http.StatusServiceUnavailable, "The queue cannot be reached. Try again shortly.")
		return
	}
	outcome = "accepted"
	s.metrics.bytes.Observe(float64(counter.n))
	// The private key is returned once and only its hash is kept, as in the API.
	writeJSON(w, http.StatusAccepted, map[string]string{
		"job_id":     id,
		"status_url": "/jobs/" + id,
		"share_key":  shareKey,
	})
}

// countingWriter counts the bytes written through it.
type countingWriter struct{ n int64 }

func (c *countingWriter) Write(p []byte) (int, error) {
	c.n += int64(len(p))
	return len(p), nil
}
