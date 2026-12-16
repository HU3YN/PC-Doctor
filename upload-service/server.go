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
	// How many uploads are checked at once (each writes a new zip and uses a
	// CPU).
	MaxParallel int64
	// How many uploads may be in flight at all, counted before the body is
	// read: each one being received is spooled to /tmp (up to MaxUploadMB),
	// so this bounds the disk they use. Further uploads get a 503.
	MaxInFlight int64
}

// Timeouts inside the upload handler. The http.Server has no WriteTimeout:
// for HTTP/1.x Go starts it when the headers have been read, so an upload
// that took longer than that to arrive (or to get a slot) was stored and
// queued, and then the reply with its share_key was cut off.
var (
	// For writing one reply, set just before it is written.
	responseWriteTimeout = 30 * time.Second
	// For waiting for a free slot once the upload has arrived.
	slotWaitTimeout = 2 * time.Minute
	// For storing the job in Redis, which is not cut short when the caller
	// leaves: Redis may have run it already.
	enqueueTimeout = 10 * time.Second
)

// busyRetryAfter is the Retry-After (seconds) sent with a 503 when full.
const busyRetryAfter = "30"

type Server struct {
	config   Config
	queue    Queue
	metrics  *metrics
	slots    chan struct{}
	inFlight chan struct{}
}

type metrics struct {
	registry *prometheus.Registry
	uploads  *prometheus.CounterVec
	bytes    prometheus.Histogram
	seconds  prometheus.Histogram
}

// queueCollector reports the queue depth and whether Redis answers. With
// Redis unreachable it reports no depth at all (it used to report -1, which
// kept the backlog alert quiet) and pcdoctor_redis_up 0.
type queueCollector struct {
	depth   func(ctx context.Context) (int64, error)
	depthD  *prometheus.Desc
	redisUp *prometheus.Desc
}

func (c *queueCollector) Describe(ch chan<- *prometheus.Desc) {
	ch <- c.depthD
	ch <- c.redisUp
}

func (c *queueCollector) Collect(ch chan<- prometheus.Metric) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	depth, err := c.depth(ctx)
	if err != nil {
		ch <- prometheus.MustNewConstMetric(c.redisUp, prometheus.GaugeValue, 0)
		return
	}
	ch <- prometheus.MustNewConstMetric(c.redisUp, prometheus.GaugeValue, 1)
	ch <- prometheus.MustNewConstMetric(c.depthD, prometheus.GaugeValue, float64(depth))
}

func newMetrics(depth func(ctx context.Context) (int64, error)) *metrics {
	m := &metrics{
		registry: prometheus.NewRegistry(),
		uploads: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "pcdoctor_upload_requests_total",
			Help: "Uploads received, by outcome (accepted, rejected, too_large, rate_limited, busy, error).",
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
	m.registry.MustRegister(m.uploads, m.bytes, m.seconds, &queueCollector{
		depth:   depth,
		depthD:  prometheus.NewDesc("pcdoctor_queue_depth", "Jobs waiting for a worker (absent while Redis is unreachable).", nil, nil),
		redisUp: prometheus.NewDesc("pcdoctor_redis_up", "1 if the upload service could reach Redis at the last scrape, else 0.", nil, nil),
	})
	return m
}

func NewServer(config Config, queue Queue) *Server {
	parallel := config.MaxParallel
	if parallel <= 0 {
		parallel = 2
	}
	inFlight := config.MaxInFlight
	if inFlight <= 0 {
		inFlight = 8
	}
	s := &Server{
		config:   config,
		queue:    queue,
		slots:    make(chan struct{}, parallel),
		inFlight: make(chan struct{}, inFlight),
	}
	s.metrics = newMetrics(queue.Depth)
	return s
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /upload", s.upload)
	mux.HandleFunc("GET /jobs/{id}", s.job)
	mux.HandleFunc("GET /healthz", s.health)
	metricsHandler := promhttp.HandlerFor(s.metrics.registry, promhttp.HandlerOpts{})
	mux.HandleFunc("GET /metrics", func(w http.ResponseWriter, r *http.Request) {
		setWriteDeadline(w)
		metricsHandler.ServeHTTP(w, r)
	})
	return mux
}

// setWriteDeadline bounds the writing of one reply, from now (the server
// itself has no WriteTimeout; see responseWriteTimeout).
func setWriteDeadline(w http.ResponseWriter) {
	// Fails only where the writer cannot do it, such as in tests.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(responseWriteTimeout))
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	setWriteDeadline(w)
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

	// Counted before the body is read: every upload being received is
	// spooled to /tmp, so without this a burst of uploads filled the disk
	// before any other limit looked at them.
	select {
	case s.inFlight <- struct{}{}:
		defer func() { <-s.inFlight }()
	default:
		outcome = "busy"
		w.Header().Set("Retry-After", busyRetryAfter)
		w.Header().Set("Connection", "close") // the body is not read
		fail(w, http.StatusServiceUnavailable, "Too many uploads at once. Try again shortly.")
		return
	}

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
	// uses CPU, so a burst of large uploads queues here, for a while.
	wait, cancelWait := context.WithTimeout(r.Context(), slotWaitTimeout)
	defer cancelWait()
	select {
	case s.slots <- struct{}{}:
		defer func() { <-s.slots }()
	case <-wait.Done():
		if r.Context().Err() != nil {
			return // the uploader left
		}
		outcome = "busy"
		w.Header().Set("Retry-After", busyRetryAfter)
		fail(w, http.StatusServiceUnavailable, "Too many uploads at once. Try again shortly.")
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
	// The form file is read where it lies: parts over 1 MB are already on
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
	// 200 characters, as the API and the worker count them, not bytes: a
	// cut mid-character left a broken one at the end.
	if runes := []rune(label); len(runes) > 200 {
		label = string(runes[:200])
	}
	job := Job{
		ID:        id,
		File:      name,
		Label:     label,
		ShareHash: hex.EncodeToString(shareHash[:]),
		SHA256:    hex.EncodeToString(fileHash[:]),
		QueuedAt:  time.Now().UTC().Format(time.RFC3339Nano),
	}
	// Not cut short if the uploader leaves now: Redis may have run the
	// transaction already, and deleting the file would fail a queued job.
	enqueueCtx, cancelEnqueue := context.WithTimeout(context.WithoutCancel(r.Context()), enqueueTimeout)
	defer cancelEnqueue()
	if err := s.queue.Enqueue(enqueueCtx, job); err != nil {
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
