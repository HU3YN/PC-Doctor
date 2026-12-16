package main

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"errors"
	"os"
	"regexp"
	"runtime"
	"strings"
	"testing"
)

func makeZip(t testing.TB, files map[string]string) []byte {
	t.Helper()
	var buffer bytes.Buffer
	writer := zip.NewWriter(&buffer)
	for name, content := range files {
		entry, err := writer.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		entry.Write([]byte(content))
	}
	writer.Close()
	return buffer.Bytes()
}

func names(t testing.TB, data []byte) map[string]string {
	t.Helper()
	archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, file := range archive.File {
		reader, _ := file.Open()
		var content bytes.Buffer
		content.ReadFrom(reader)
		out[file.Name] = content.String()
	}
	return out
}

const mb = 1024 * 1024

func TestKeepsOnlyKnownFilesUnderTheirOwnNames(t *testing.T) {
	data := makeZip(t, map[string]string{
		"run/manifest.json":       `{"schema_version": 1}`,
		"run/SPECS.JSON":          `{}`,
		"run/passwords.txt":       "secret",
		"../../etc/manifest.json": "escape",
		"a/b/c/events.json":       "too deep",
		"run\\disks.json":         "{}",
	})
	clean, kept, err := CleanRun(data, mb)
	if err != nil {
		t.Fatal(err)
	}
	got := names(t, clean)
	if strings.Join(kept, ",") != "disks.json,manifest.json,specs.json" {
		t.Fatalf("kept %v", kept)
	}
	if got["manifest.json"] != `{"schema_version": 1}` {
		t.Fatalf("the two-part path should beat the three-part one, got %q", got["manifest.json"])
	}
	for name := range got {
		if strings.ContainsAny(name, "/\\") || !runFiles[name] {
			t.Fatalf("unexpected entry %q", name)
		}
	}
}

func TestShallowerCopyWins(t *testing.T) {
	data := makeZip(t, map[string]string{"run/specs.json": "inner", "specs.json": "outer"})
	clean, _, err := CleanRun(data, mb)
	if err != nil || names(t, clean)["specs.json"] != "outer" {
		t.Fatalf("got %v %v", names(t, clean), err)
	}
}

func TestRejections(t *testing.T) {
	many := map[string]string{}
	for i := 0; i < maxArchiveEntries+1; i++ {
		many[strings.Repeat("x", i+1)] = ""
	}
	cases := map[string]struct {
		data []byte
		want string
	}{
		"empty":       {nil, "empty"},
		"not a run":   {[]byte("hello there"), "not a PC Doctor run"},
		"broken zip":  {[]byte("PK\x03\x04 broken"), "damaged"},
		"no known":    {makeZip(t, map[string]string{"notes.txt": "x"}), "No PC Doctor files"},
		"too many":    {makeZip(t, many), "far more files"},
		"unpacks big": {makeZip(t, map[string]string{"sensors.csv": strings.Repeat("0", 2*mb)}), "over the limit"},
	}
	for name, c := range cases {
		_, _, err := CleanRun(c.data, mb)
		var upload *UploadError
		if !errors.As(err, &upload) || !strings.Contains(upload.Message, c.want) {
			t.Errorf("%s: got %v, want a message containing %q", name, err, c.want)
		}
	}
}

func TestBarePresentMonCSV(t *testing.T) {
	csv := []byte("\xef\xbb\xbfApplication,ProcessID, MsBetweenPresents \ngame.exe,1,16.6\n")
	clean, kept, err := CleanRun(csv, mb)
	if err != nil || len(kept) != 1 || kept[0] != "presentmon.csv" {
		t.Fatalf("got %v %v", kept, err)
	}
	if names(t, clean)["presentmon.csv"] != string(csv) {
		t.Fatal("the CSV should be stored unchanged")
	}
}

// go test -fuzz=FuzzCleanRun  (Phase 9: whatever comes in, never panic and
// never emit a file name outside the known list).
// The first line and the spaces around a column follow Python's
// str.splitlines() and str.strip(), as in _looks_like_presentmon_csv: before,
// "\vframetime" passed here and was refused by the API. The expected values
// were checked against the Python function.
func TestPresentMonHeaderIsReadLikeTheAPI(t *testing.T) {
	for data, want := range map[string]bool{
		"\vframetime,x\n1,2\n":                      false, // \v ends the first line in Python
		"\fframetime,x\n":                           false,
		"frametime\x1c,x\n":                         true, // \x1c ends the line
		"frametime\x1f,x\n":                         true, // \x1f is a space to str.strip()
		"\xef\xbb\xbf\x1dframetime\n":               false,
		"x,\u2028frametime\n":                       false,
		"x,\u0085frametime\n":                       false,
		"x,\x85frametime\n":                         false, // not UTF-8: not a line break either
		"\xa0frametime,x\n":                         false,
		"a,\rFrameTime\n":                           false,
		"FRAMET\u0130ME,x\n":                        false, // Go's ToLower made this "frametime"
		"Application, MsBetweenPresents\r\n1,2\r\n": true,
		"x,\u00a0FrameTime\u3000,y\n":               true,
	} {
		if got := looksLikePresentMonCSV([]byte(data)); got != want {
			t.Errorf("%q: got %v, want %v", data, got, want)
		}
	}
}

func FuzzCleanRun(f *testing.F) {
	f.Add(makeZip(f, map[string]string{"manifest.json": "{}", "x/specs.json": "{}"}))
	f.Add([]byte("Application,MsBetweenPresents\na,1\n"))
	f.Add([]byte("PK\x03\x04"))
	f.Fuzz(func(t *testing.T, data []byte) {
		clean, kept, err := CleanRun(data, 4*mb)
		if err != nil {
			return
		}
		for name := range names(t, clean) {
			if !runFiles[name] {
				t.Fatalf("emitted %q", name)
			}
		}
		if len(kept) == 0 {
			t.Fatal("accepted an upload with no files")
		}
	})
}

// A small zip that unpacks to a lot must not be held in memory unpacked:
// the upload service runs with a memory limit (deploy/k8s/app.yaml).
func TestZipBombIsNotHeldInMemoryUnpacked(t *testing.T) {
	const unpacked = 300 << 20 // 300 MB of zeros, under a 1 GB limit
	var archive bytes.Buffer
	writer := zip.NewWriter(&archive)
	entry, err := writer.Create("presentmon.csv")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := entry.Write([]byte("Application,MsBetweenPresents\n")); err != nil {
		t.Fatal(err)
	}
	zeros := make([]byte, 1<<20)
	for i := 0; i < unpacked>>20; i++ {
		if _, err := entry.Write(zeros); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}

	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	clean, _, err := CleanRun(archive.Bytes(), 1<<30)
	runtime.ReadMemStats(&after)
	if err != nil {
		t.Fatal(err)
	}
	allocated := after.TotalAlloc - before.TotalAlloc
	t.Logf("zip %d KB, cleaned %d KB, allocated %d MB", archive.Len()>>10, len(clean)>>10, allocated>>20)
	if allocated > 64<<20 {
		t.Fatalf("checking a %d MB bomb allocated %d MB: it is being held unpacked", unpacked>>20, allocated>>20)
	}
}

// indexOnlyZip is one local header and then nothing but a central directory
// of tiny records: the shape that made archive/zip use gigabytes before the
// file-count check could run (security audit, 2026-12-10).
func indexOnlyZip(entries int, declared int) []byte {
	var out bytes.Buffer
	local := make([]byte, 30)
	copy(local, "PK\x03\x04")
	binary.LittleEndian.PutUint16(local[26:], 1)
	out.Write(local)
	out.WriteString("a")
	record := make([]byte, 46)
	copy(record, "PK\x01\x02")
	binary.LittleEndian.PutUint16(record[28:], 1)
	start := out.Len()
	for i := 0; i < entries; i++ {
		out.Write(record)
		out.WriteString("a")
	}
	end := make([]byte, 22)
	copy(end, "PK\x05\x06")
	if declared > 0xFFFF {
		declared = 0xFFFF
	}
	binary.LittleEndian.PutUint16(end[8:], uint16(declared))
	binary.LittleEndian.PutUint16(end[10:], uint16(declared))
	binary.LittleEndian.PutUint32(end[12:], uint32(out.Len()-start))
	binary.LittleEndian.PutUint32(end[16:], uint32(start))
	out.Write(end)
	return out.Bytes()
}

func TestHugeZipIndexIsRefusedBeforeParsing(t *testing.T) {
	for _, declared := range []int{50_000, 1} {
		data := indexOnlyZip(50_000, declared)
		before := runtime.MemStats{}
		runtime.GC()
		runtime.ReadMemStats(&before)
		_, _, err := CleanRun(data, 1<<20)
		after := runtime.MemStats{}
		runtime.ReadMemStats(&after)
		var upload *UploadError
		if !errors.As(err, &upload) || !strings.Contains(upload.Message, "far more files") {
			t.Fatalf("declared %d: got %v", declared, err)
		}
		if grew := after.TotalAlloc - before.TotalAlloc; grew > 1<<20 {
			t.Fatalf("declared %d: allocated %d bytes refusing it", declared, grew)
		}
	}
}

func TestZip64EndRecordIsRefused(t *testing.T) {
	data := indexOnlyZip(1, 1)
	locator := make([]byte, 20)
	copy(locator, "PK\x06\x07")
	withLocator := append(append(append([]byte{}, data[:len(data)-22]...), locator...), data[len(data)-22:]...)
	if _, _, err := CleanRun(withLocator, 1<<20); err == nil {
		t.Fatal("a zip64 end record was accepted")
	}
}

func TestRealRunPassesTheIndexCheck(t *testing.T) {
	data := makeZip(t, map[string]string{"manifest.json": "{}", "events.json": "[]"})
	if directoryTooBig(data) {
		t.Fatal("an ordinary run was refused")
	}
}

// The same allow-list as the API (api/pcdoctor_api/services/ingest.py
// RUN_FILES): a file one service keeps and the other drops would make the
// two answer differently for the same upload.
func TestAllowListMatchesTheAPI(t *testing.T) {
	source, err := os.ReadFile("../api/pcdoctor_api/services/ingest.py")
	if err != nil {
		t.Skip("the API's source is not next to this folder")
	}
	text := string(source)
	start := strings.Index(text, "RUN_FILES = frozenset(")
	end := strings.Index(text[start:], "\n)\n")
	if start < 0 || end < 0 {
		t.Fatal("RUN_FILES not found in ingest.py")
	}
	api := map[string]bool{}
	for _, match := range regexp.MustCompile(`"([a-z_]+\.(?:json|csv|log))"`).FindAllStringSubmatch(text[start:start+end], -1) {
		api[match[1]] = true
	}
	if len(api) != len(runFiles) {
		t.Fatalf("the API keeps %v, this service %v", api, runFiles)
	}
	for name := range api {
		if !runFiles[name] {
			t.Fatalf("%s is kept by the API but not here", name)
		}
	}
	if !runFiles["events_all.json"] {
		t.Fatal("events_all.json (collector -AllEvents) must be kept")
	}
}

func TestEventsAllIsKept(t *testing.T) {
	data := makeZip(t, map[string]string{
		"manifest.json":   `{"schema_version": 1}`,
		"events_all.json": `{"events": []}`,
		"system.evtx":     "never uploaded",
	})
	_, kept, err := CleanRun(data, mb)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(kept, ",") != "events_all.json,manifest.json" {
		t.Fatalf("kept %v", kept)
	}
}

// File names are read the way ingest.py reads them (PurePosixPath and
// str.lower), so both services keep the same files for the same upload.
func TestNamesAreReadLikeTheAPI(t *testing.T) {
	cases := map[string]bool{ // name in the zip: kept by the API
		"manifest.json":          true,
		"/manifest.json":         true, // parts: "/", "manifest.json"
		"/run/manifest.json":     false,
		"\\run\\manifest.json":   false,
		"//manifest.json":        true,
		"///run/manifest.json":   false,
		"MAN\u0130FEST.json":     false, // Python lowers U+0130 to "i" and a combining dot
		"DIS\u212aS.json":        true,  // the Kelvin sign lowers to "k" in both
		"run/./manifest.json":    true,
		"run/../manifest.json":   false,
		"C:\\run\\manifest.json": false,
	}
	for name, kept := range cases {
		_, got, err := CleanRun(makeZip(t, map[string]string{name: "{}"}), mb)
		if kept != (err == nil && len(got) == 1) {
			t.Errorf("%q: kept %v (%v), the API keeps it: %v", name, got, err, kept)
		}
	}
}

// ingest.py takes an entry as a folder only when its name ends in "/"
// (ZipInfo.is_dir). A file whose attributes say "folder" is still read.
func TestOnlyANameEndingInASlashIsAFolder(t *testing.T) {
	var buffer bytes.Buffer
	writer := zip.NewWriter(&buffer)
	header := &zip.FileHeader{Name: "manifest.json", Method: zip.Deflate}
	header.CreatorVersion = 0 // MS-DOS attributes
	header.ExternalAttrs = 0x10
	entry, _ := writer.CreateHeader(header)
	entry.Write([]byte("{}"))
	writer.Close()
	_, kept, err := CleanRun(buffer.Bytes(), mb)
	if err != nil || strings.Join(kept, ",") != "manifest.json" {
		t.Fatalf("kept %v, %v", kept, err)
	}
}

// ingest.py checks the total size before a password: a run that is both
// gets the size message, from both services.
func TestTooBigIsCheckedBeforeThePassword(t *testing.T) {
	var buffer bytes.Buffer
	writer := zip.NewWriter(&buffer)
	header := &zip.FileHeader{Name: "sensors.csv", Method: zip.Store, Flags: 0x1}
	entry, _ := writer.CreateHeader(header)
	entry.Write([]byte(strings.Repeat("0", 2*mb)))
	writer.Close()
	_, _, err := CleanRun(buffer.Bytes(), mb)
	var upload *UploadError
	if !errors.As(err, &upload) || !strings.Contains(upload.Message, "over the limit") {
		t.Fatalf("got %v", err)
	}
}

// ingest.py looks for end records only in the last 22 + 65,535 bytes, where
// one can be. The 20 bytes read before that are for the zip64 locator only;
// an end record found there made this service refuse a run the API takes.
func TestEndRecordsAreLookedForWhereTheAPILooks(t *testing.T) {
	data := make([]byte, 200_000)
	copy(data, "PK\x03\x04")
	fake := len(data) - (22 + 0xFFFF) - 5
	copy(data[fake:], "PK\x05\x06")
	binary.LittleEndian.PutUint16(data[fake+10:], 0xFFFF)
	if directoryTooBig(data) {
		t.Fatal("an end record before the last 22 + 65,535 bytes was read")
	}
	inside := len(data) - (22 + 0xFFFF)
	copy(data[inside:], data[fake:fake+22])
	if !directoryTooBig(data) {
		t.Fatal("an end record in the last 22 + 65,535 bytes was missed")
	}
}
