package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func testServer(t *testing.T, change func(*Config)) (*Server, *redis.Client, string) {
	t.Helper()
	mini := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: mini.Addr()})
	config := Config{SpoolDir: t.TempDir(), MaxUploadMB: 1, MaxUnpackedMB: 2, UploadsPerHour: 3}
	if change != nil {
		change(&config)
	}
	return NewServer(config, &redisQueue{client: client}), client, config.SpoolDir
}

func formBody(field string, data []byte, label string) ([]byte, string) {
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	part, _ := form.CreateFormFile(field, "../../evil name.zip")
	part.Write(data)
	form.WriteField("label", label)
	form.Close()
	return body.Bytes(), form.FormDataContentType()
}

func post(t *testing.T, s *Server, field string, data []byte, label string) *httptest.ResponseRecorder {
	t.Helper()
	return postWith(t, s.Handler(), httptest.NewRequest(http.MethodPost, "/upload", nil), field, data, label)
}

func postWith(t *testing.T, handler http.Handler, request *http.Request, field string, data []byte, label string) *httptest.ResponseRecorder {
	t.Helper()
	body, contentType := formBody(field, data, label)
	request.Body = io.NopCloser(bytes.NewReader(body))
	request.ContentLength = int64(len(body))
	request.Header.Set("Content-Type", contentType)
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)
	return recorder
}

func TestUploadIsStoredAndQueued(t *testing.T) {
	s, client, spool := testServer(t, nil)
	run := makeZip(t, map[string]string{"run/manifest.json": "{}", "run/extra.exe": "MZ"})
	response := post(t, s, "file", run, "  bench 3  ")
	if response.Code != http.StatusAccepted {
		t.Fatalf("status %d: %s", response.Code, response.Body)
	}
	var reply map[string]string
	json.Unmarshal(response.Body.Bytes(), &reply)

	raw, err := client.LPop(context.Background(), jobsKey).Bytes()
	if err != nil {
		t.Fatal("no job on the queue: ", err)
	}
	var job Job
	json.Unmarshal(raw, &job)
	if job.ID != reply["job_id"] || job.Label != "bench 3" || job.File != job.ID+".zip" {
		t.Fatalf("job %+v", job)
	}
	if strings.Contains(string(raw), reply["share_key"]) || len(job.ShareHash) != 64 {
		t.Fatal("the queue must hold the key's hash, never the key")
	}
	stored, err := os.ReadFile(filepath.Join(spool, job.File))
	if err != nil {
		t.Fatal(err)
	}
	if got := names(t, stored); len(got) != 1 || got["manifest.json"] != "{}" {
		t.Fatalf("stored %v", got)
	}
	if sum := sha256.Sum256(stored); hex.EncodeToString(sum[:]) != job.SHA256 {
		t.Fatal("the queued hash is not the stored file's")
	}
	if leftovers, _ := filepath.Glob(filepath.Join(spool, ".incoming-*")); len(leftovers) != 0 {
		t.Fatalf("temporary files left: %v", leftovers)
	}

	status := httptest.NewRecorder()
	s.Handler().ServeHTTP(status, httptest.NewRequest(http.MethodGet, reply["status_url"], nil))
	if status.Code != 200 || !strings.Contains(status.Body.String(), `"queued"`) {
		t.Fatalf("status %d %s", status.Code, status.Body)
	}
	missing := httptest.NewRecorder()
	s.Handler().ServeHTTP(missing, httptest.NewRequest(http.MethodGet, "/jobs/nope", nil))
	if missing.Code != 404 {
		t.Fatalf("unknown job answered %d", missing.Code)
	}
}

func TestBadUploadsAreRefusedAndLeaveNothingBehind(t *testing.T) {
	s, client, spool := testServer(t, func(c *Config) { c.UploadsPerHour = 100 })
	checks := []struct {
		name  string
		field string
		data  []byte
		want  int
	}{
		{"not a run", "file", []byte("hello"), 400},
		{"wrong field", "upload", makeZip(t, map[string]string{"manifest.json": "{}"}), 400},
		{"over the upload limit", "file", bytes.Repeat([]byte("PK\x03\x04"), 300_000), 413},
		{"unpacks too large", "file", makeZip(t, map[string]string{"sensors.csv": strings.Repeat("0", 3*mb)}), 400},
	}
	for _, check := range checks {
		if got := post(t, s, check.field, check.data, "").Code; got != check.want {
			t.Errorf("%s: status %d, want %d", check.name, got, check.want)
		}
	}
	if left, _ := os.ReadDir(spool); len(left) != 0 {
		t.Errorf("%d file(s) left in the spool folder", len(left))
	}
	if depth, _ := client.LLen(context.Background(), jobsKey).Result(); depth != 0 {
		t.Errorf("%d job(s) queued for refused uploads", depth)
	}
}

func TestRateLimitPerAddress(t *testing.T) {
	s, _, _ := testServer(t, nil)
	run := makeZip(t, map[string]string{"manifest.json": "{}"})
	for i := 0; i < 3; i++ {
		if code := post(t, s, "file", run, "").Code; code != http.StatusAccepted {
			t.Fatalf("upload %d answered %d", i+1, code)
		}
	}
	if code := post(t, s, "file", run, "").Code; code != http.StatusTooManyRequests {
		t.Fatalf("the fourth upload answered %d", code)
	}
}

func TestHealthAndMetrics(t *testing.T) {
	s, client, _ := testServer(t, nil)
	post(t, s, "file", makeZip(t, map[string]string{"manifest.json": "{}"}), "")
	metrics := httptest.NewRecorder()
	s.Handler().ServeHTTP(metrics, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	for _, want := range []string{`pcdoctor_upload_requests_total{outcome="accepted"} 1`, "pcdoctor_queue_depth 1"} {
		if !strings.Contains(metrics.Body.String(), want) {
			t.Errorf("metrics lack %q", want)
		}
	}
	if !strings.Contains(metrics.Body.String(), "pcdoctor_redis_up 1") {
		t.Error("metrics lack pcdoctor_redis_up 1")
	}
	client.Close() // Redis gone: say so instead of pretending
	// No depth at all rather than -1, which kept the backlog alert quiet,
	// and pcdoctor_redis_up 0 for the alert that says Redis is gone.
	metrics = httptest.NewRecorder()
	s.Handler().ServeHTTP(metrics, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	if body := metrics.Body.String(); strings.Contains(body, "pcdoctor_queue_depth ") || !strings.Contains(body, "pcdoctor_redis_up 0") {
		t.Errorf("metrics with Redis gone:\n%s", body)
	}
	health := httptest.NewRecorder()
	s.Handler().ServeHTTP(health, httptest.NewRequest(http.MethodGet, "/healthz", nil))
	if health.Code != http.StatusServiceUnavailable {
		t.Fatalf("health answered %d with Redis gone", health.Code)
	}
}

// The rate-limit counter gets its expiry in the same transaction that creates
// it, so it can never be left without one.
func TestRateLimitCounterAlwaysExpires(t *testing.T) {
	mini := miniredis.RunT(t)
	queue := &redisQueue{client: redis.NewClient(&redis.Options{Addr: mini.Addr()})}
	ctx := context.Background()
	for i, want := range []bool{true, true, false} {
		allowed, err := queue.Allow(ctx, "pcdoctor:limit:test", 2, time.Hour)
		if err != nil || allowed != want {
			t.Fatalf("call %d: allowed=%v err=%v, want %v", i+1, allowed, err, want)
		}
	}
	if ttl := mini.TTL("pcdoctor:limit:test"); ttl != time.Hour {
		t.Fatalf("the counter's expiry is %v, want 1h", ttl)
	}
	mini.FastForward(time.Hour + time.Second)
	if allowed, _ := queue.Allow(ctx, "pcdoctor:limit:test", 2, time.Hour); !allowed {
		t.Fatal("still blocked after the window")
	}
}

func TestRateLimitCountsAnIPv6CallerByIts64(t *testing.T) {
	// Same cases as test_rate_limits_count_an_ipv6_caller_by_its_64 in the API.
	for address, expected := range map[string]string{
		"203.0.113.9":          "203.0.113.9",
		"::ffff:203.0.113.9":   "203.0.113.9",
		"2001:db8:1:2:aaaa::1": "2001:db8:1:2::/64",
		"2001:db8:1:2:bbbb::7": "2001:db8:1:2::/64",
		"fe80::1%eth0":         "fe80::/64",
		"testclient":           "testclient",
	} {
		if got := rateLimitAddress(address); got != expected {
			t.Errorf("%s: got %s, want %s", address, got, expected)
		}
	}
}

// The server has no WriteTimeout: it ran from the end of the headers, so an
// upload that took longer to arrive than the timeout was stored and queued
// and then its reply, with the only copy of the share_key, was dropped (the
// client saw EOF). Here the reply timeout is short and the body slow.
func TestSlowUploadStillGetsItsReply(t *testing.T) {
	defer func(old time.Duration) { responseWriteTimeout = old }(responseWriteTimeout)
	responseWriteTimeout = 200 * time.Millisecond
	s, client, _ := testServer(t, nil)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	server := newHTTPServer("", s.Handler())
	go server.Serve(listener)
	t.Cleanup(func() { server.Close() })

	body, contentType := formBody("file", makeZip(t, map[string]string{"manifest.json": "{}"}), "slow")
	reader, writer := io.Pipe()
	go func() {
		writer.Write(body[:len(body)/2])
		time.Sleep(5 * responseWriteTimeout)
		writer.Write(body[len(body)/2:])
		writer.Close()
	}()
	request, _ := http.NewRequest(http.MethodPost, "http://"+listener.Addr().String()+"/upload", reader)
	request.ContentLength = int64(len(body))
	request.Header.Set("Content-Type", contentType)
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal("no reply to a slow upload: ", err)
	}
	defer response.Body.Close()
	var reply map[string]string
	json.NewDecoder(response.Body).Decode(&reply)
	if response.StatusCode != http.StatusAccepted || reply["share_key"] == "" {
		t.Fatalf("status %d, reply %v", response.StatusCode, reply)
	}
	if depth, _ := client.LLen(context.Background(), jobsKey).Result(); depth != 1 {
		t.Fatalf("%d job(s) queued", depth)
	}
}

// Uploads in flight are counted before the body is read (each is spooled
// to /tmp while it arrives); past the cap the answer is 503 with
// Retry-After, and the refused upload does not use up the hourly limit.
func TestTooManyUploadsInFlightAreTurnedAway(t *testing.T) {
	s, _, spool := testServer(t, func(c *Config) { c.MaxInFlight = 2 })
	s.inFlight <- struct{}{}
	s.inFlight <- struct{}{}
	run := makeZip(t, map[string]string{"manifest.json": "{}"})
	response := post(t, s, "file", run, "")
	if response.Code != http.StatusServiceUnavailable || response.Header().Get("Retry-After") == "" {
		t.Fatalf("status %d, Retry-After %q", response.Code, response.Header().Get("Retry-After"))
	}
	if left, _ := os.ReadDir(spool); len(left) != 0 {
		t.Fatalf("%d file(s) stored for a refused upload", len(left))
	}
	<-s.inFlight
	<-s.inFlight
	for i := 0; i < 3; i++ { // UploadsPerHour is 3
		if code := post(t, s, "file", run, "").Code; code != http.StatusAccepted {
			t.Fatalf("upload %d after the burst answered %d", i+1, code)
		}
	}
	metrics := httptest.NewRecorder()
	s.Handler().ServeHTTP(metrics, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	if !strings.Contains(metrics.Body.String(), `pcdoctor_upload_requests_total{outcome="busy"} 1`) {
		t.Error("the refused upload is not counted as busy")
	}
}

// An upload that arrived but finds no free slot in time gets a 503 too,
// not a reply that never comes.
func TestWaitingForASlotIsBounded(t *testing.T) {
	defer func(old time.Duration) { slotWaitTimeout = old }(slotWaitTimeout)
	slotWaitTimeout = 50 * time.Millisecond
	s, _, spool := testServer(t, func(c *Config) { c.MaxParallel = 1 })
	s.slots <- struct{}{}
	defer func() { <-s.slots }()
	response := post(t, s, "file", makeZip(t, map[string]string{"manifest.json": "{}"}), "")
	if response.Code != http.StatusServiceUnavailable || response.Header().Get("Retry-After") == "" {
		t.Fatalf("status %d, Retry-After %q", response.Code, response.Header().Get("Retry-After"))
	}
	if left, _ := os.ReadDir(spool); len(left) != 0 {
		t.Fatalf("%d file(s) stored", len(left))
	}
}

// leavingQueue is the uploader disconnecting while the job is being queued.
type leavingQueue struct {
	Queue
	leave context.CancelFunc
}

func (q leavingQueue) Enqueue(ctx context.Context, job Job) error {
	q.leave()
	return q.Queue.Enqueue(ctx, job)
}

// A disconnect while the job is queued must not fail it: with the request's
// own context Redis could run the transaction and the handler still saw an
// error and deleted the file of a queued job.
func TestAnUploaderLeavingWhileQueuingDoesNotLoseTheFile(t *testing.T) {
	mini := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: mini.Addr()})
	ctx, leave := context.WithCancel(context.Background())
	defer leave()
	config := Config{SpoolDir: t.TempDir(), MaxUploadMB: 1, MaxUnpackedMB: 2, UploadsPerHour: 3}
	s := NewServer(config, leavingQueue{Queue: &redisQueue{client: client}, leave: leave})
	request := httptest.NewRequestWithContext(ctx, http.MethodPost, "/upload", nil)
	postWith(t, s.Handler(), request, "file", makeZip(t, map[string]string{"manifest.json": "{}"}), "")
	raw, err := client.LPop(context.Background(), jobsKey).Bytes()
	if err != nil {
		t.Fatal("the job was not queued: ", err)
	}
	var job Job
	json.Unmarshal(raw, &job)
	if _, err := os.Stat(filepath.Join(config.SpoolDir, job.File)); err != nil {
		t.Fatal("the queued job's file is gone: ", err)
	}
}

// The label is cut to 200 characters, as the worker and the API cut it,
// never in the middle of one: a label in Chinese or with accents lost its
// last character and most of its length when cut at 200 bytes.
func TestLongLabelIsCutByCharacters(t *testing.T) {
	s, client, _ := testServer(t, nil)
	label := strings.Repeat("été ", 30) + strings.Repeat("測", 150)
	response := post(t, s, "file", makeZip(t, map[string]string{"manifest.json": "{}"}), label)
	if response.Code != http.StatusAccepted {
		t.Fatalf("status %d: %s", response.Code, response.Body)
	}
	raw, _ := client.LPop(context.Background(), jobsKey).Bytes()
	var job Job
	json.Unmarshal(raw, &job)
	want := string([]rune(label)[:200])
	if job.Label != want {
		t.Fatalf("label %q (%d characters), want the first 200: %q", job.Label, len([]rune(job.Label)), want)
	}
}

// The worker checks each upload again (ingest.py) with its own limits, so in
// Compose it must get every limit the upload service gets: with
// PCDOCTOR_MAX_UPLOAD_MB=500 in .env this service took a 300 MB run and the
// worker, still at 200, failed it.
func TestComposeWorkerHasTheUploadLimits(t *testing.T) {
	source, err := os.ReadFile("../docker-compose.scale.yml")
	if err != nil {
		t.Skip("docker-compose.scale.yml is not next to this folder")
	}
	services := map[string]string{}
	current := ""
	for _, line := range strings.Split(string(source), "\n") {
		if strings.HasPrefix(line, "  ") && !strings.HasPrefix(line, "   ") && strings.HasSuffix(line, ":") {
			current = strings.TrimSuffix(strings.TrimSpace(line), ":")
			continue
		}
		if line != "" && !strings.HasPrefix(line, " ") {
			current = ""
		}
		if current != "" {
			services[current] += strings.TrimSpace(line) + "\n"
		}
	}
	if services["upload"] == "" || services["worker"] == "" {
		t.Fatal("no upload or worker service found")
	}
	for _, line := range strings.Split(services["upload"], "\n") {
		if strings.HasPrefix(line, "PCDOCTOR_MAX_") && !strings.Contains(services["worker"], line+"\n") {
			t.Errorf("the worker lacks %q", line)
		}
	}
}
