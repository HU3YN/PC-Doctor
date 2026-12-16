package main

// Checking an uploaded run. This mirrors api/pcdoctor_api/services/ingest.py:
// the same file names, the same limits, the same messages. An upload is
// untrusted, so only known file names are read, sizes are counted while
// reading (the size a zip declares can lie), and nothing in the archive can
// choose where a file is written.

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"sort"
	"strings"
	"unicode"
)

// The only files a run may contain. Anything else in the archive is ignored.
var runFiles = map[string]bool{
	"manifest.json":    true,
	"specs.json":       true,
	"events.json":      true,
	"events_all.json":  true, // optional: only with collector -AllEvents
	"disks.json":       true,
	"presentmon.csv":   true,
	"sensors.csv":      true,
	"sensors_raw.json": true,
	"collector.log":    true,
}

const maxArchiveEntries = 200

// A run's file index (the zip's central directory) is a few kilobytes.
const maxDirectoryBytes = 1024 * 1024

// directoryTooBig is true if the zip's own end record says its index is far
// larger than a run's. archive/zip parses every index entry into memory before
// anything can count them, so a small upload with millions of tiny entries
// could use gigabytes. Every end record in the tail is checked, since readers
// differ in which one they use, and zip64 is refused: a run is far below its
// limits. Same rule as _directory_too_big in ingest.py.
func directoryTooBig(data []byte) bool {
	tooBig, _ := directoryTooBigAt(bytes.NewReader(data), int64(len(data)))
	return tooBig
}

// directoryTooBigAt reads only the tail of the upload, where the end record is.
func directoryTooBigAt(src io.ReaderAt, total int64) (bool, error) {
	const endSize = 22
	signature := []byte("PK\x05\x06")
	// The end record is within the last 64 KB (its comment); 20 more bytes
	// hold the zip64 locator that would sit right before it.
	length := int64(endSize + 0xFFFF + 20)
	if length > total {
		length = total
	}
	base := total - length
	tail := make([]byte, length)
	if _, err := src.ReadAt(tail, base); err != nil && err != io.EOF {
		return false, err
	}
	end := len(tail)
	for {
		found := bytes.LastIndex(tail[:end], signature)
		// The 20 bytes read before the last 22 + 65,535 are for the zip64
		// locator: an end record cannot start there, and ingest.py does not
		// look there.
		if found < 0 || base+int64(found) < total-int64(endSize+0xFFFF) {
			return false, nil
		}
		if found+endSize <= len(tail) {
			record := tail[found : found+endSize]
			position := base + int64(found)
			entries := int64(binary.LittleEndian.Uint16(record[10:12]))
			size := int64(binary.LittleEndian.Uint32(record[12:16]))
			offset := int64(binary.LittleEndian.Uint32(record[16:20]))
			if entries > maxArchiveEntries ||
				size > maxDirectoryBytes ||
				// Readers that trust the offset parse from there to the end.
				total-offset > maxDirectoryBytes+(total-position) ||
				size == 0xFFFFFFFF || offset == 0xFFFFFFFF ||
				(found >= 20 && bytes.HasPrefix(tail[found-20:found], []byte("PK\x06\x07"))) {
				return true, nil
			}
		}
		end = found
	}
}

// UploadError is a problem with the upload that is safe to show to the user.
type UploadError struct{ Message string }

func (e *UploadError) Error() string { return e.Message }

func reject(format string, args ...any) error {
	return &UploadError{Message: fmt.Sprintf(format, args...)}
}

func isZip(data []byte) bool {
	return len(data) >= 4 && (bytes.Equal(data[:4], []byte("PK\x03\x04")) || bytes.Equal(data[:4], []byte("PK\x05\x06")))
}

// looksLikePresentMonCSV is _looks_like_presentmon_csv in ingest.py, which
// decodes the first 4 KB as UTF-8 and takes the first line of splitlines():
// the line, the spaces around each column and the lower-casing all follow
// Python's rules, so both services accept exactly the same files.
func looksLikePresentMonCSV(data []byte) bool {
	head := data
	if len(head) > 4096 {
		head = head[:4096]
	}
	head = bytes.TrimPrefix(head, []byte("\xef\xbb\xbf"))
	line := string(head)
	if end := strings.IndexFunc(line, isPythonLineBreak); end >= 0 {
		line = line[:end]
	}
	for _, column := range strings.Split(line, ",") {
		switch asciiLower(strings.TrimFunc(column, isPythonSpace)) {
		case "msbetweenpresents", "frametime":
			return true
		}
	}
	return false
}

// isPythonLineBreak is true for the characters str.splitlines() breaks at.
// Go's own line handling stops only at \n.
func isPythonLineBreak(r rune) bool {
	switch r {
	case '\n', '\r', '\v', '\f', 0x1c, 0x1d, 0x1e, 0x85, 0x2028, 0x2029:
		return true
	}
	return false
}

// isPythonSpace is true for what str.strip() removes (str.isspace): Go's
// unicode.IsSpace plus the separators \x1c to \x1f.
func isPythonSpace(r rune) bool {
	return unicode.IsSpace(r) || (r >= 0x1c && r <= 0x1f)
}

// asciiLower lower-cases A to Z only. The names compared are plain ASCII,
// and in Python no other character lowers to one of their letters, while
// Go's strings.ToLower turns U+0130 into "i" ("FRAMET\u0130ME" would pass).
func asciiLower(s string) string {
	return strings.Map(func(r rune) rune {
		if 'A' <= r && r <= 'Z' {
			return r + 'a' - 'A'
		}
		return r
	}, s)
}

// depth is the number of path parts, with either kind of slash, counted as
// PurePosixPath counts them in ingest.py: a leading slash is a part of its
// own, so "/run/manifest.json" is three parts deep there and here.
func splitName(name string) (base string, depth int) {
	name = strings.ReplaceAll(name, "\\", "/")
	parts := []string{}
	if strings.HasPrefix(name, "/") {
		parts = append(parts, "/")
	}
	for _, part := range strings.Split(name, "/") {
		if part != "" && part != "." {
			parts = append(parts, part)
		}
	}
	if len(parts) == 0 || parts[len(parts)-1] == "/" {
		return "", 0
	}
	return pythonLower(parts[len(parts)-1]), len(parts)
}

// pythonLower is str.lower: Go lowers U+0130 to a plain "i", Python to "i"
// and a combining dot, so "MAN\u0130FEST.json" is not manifest.json there.
func pythonLower(s string) string {
	return strings.ToLower(strings.ReplaceAll(s, "\u0130", "i\u0307"))
}

// CleanRun checks an upload and returns a new zip holding only the known
// files, under their own names. A bare PresentMon CSV becomes a one-file run.
func CleanRun(data []byte, maxUnpacked int64) ([]byte, []string, error) {
	var out bytes.Buffer
	names, err := CleanRunTo(&out, bytes.NewReader(data), int64(len(data)), maxUnpacked)
	if err != nil {
		return nil, nil, err
	}
	return out.Bytes(), names, nil
}

// CleanRunTo is CleanRun writing the cleaned zip to out, so the server can
// stream it to the spool file instead of holding a second copy in memory.
// On an error, out holds a partial zip that the caller must discard.
//
// The upload is read where it lies (src: the server's spooled form file), never
// copied into memory whole: three 190 MB uploads at once took the process to
// 949 MB, over the 768 MB pod limit (2026-12-10).
func CleanRunTo(out io.Writer, src io.ReaderAt, size int64, maxUnpacked int64) ([]string, error) {
	if size <= 0 {
		return nil, reject("The uploaded file is empty.")
	}
	head := make([]byte, min(size, 4096))
	if _, err := src.ReadAt(head, 0); err != nil && err != io.EOF {
		return nil, err
	}
	// The cleaned run is written as we read. Each file goes straight from the
	// upload into a new zip, compressed again, so a zip bomb never sits in
	// memory unpacked: memory follows the compressed size, not the unpacked one.
	writer := zip.NewWriter(out)
	if !isZip(head) {
		if !looksLikePresentMonCSV(head) {
			return nil, reject("This is not a PC Doctor run. Upload the .zip the collector made, or a PresentMon .csv file.")
		}
		if size > maxUnpacked {
			return nil, reject("The run unpacks to more than %d MB, which is over the limit.", maxUnpacked/(1024*1024))
		}
		entry, err := writer.Create("presentmon.csv")
		if err != nil {
			return nil, err
		}
		if _, err := io.Copy(entry, io.NewSectionReader(src, 0, size)); err != nil {
			return nil, err
		}
		if err := writer.Close(); err != nil {
			return nil, err
		}
		return []string{"presentmon.csv"}, nil
	}

	indexTooBig, err := directoryTooBigAt(src, size)
	if err != nil {
		return nil, err
	}
	if indexTooBig {
		return nil, reject("The zip has far more files than a PC Doctor run contains.")
	}
	archive, err := zip.NewReader(src, size)
	if err != nil {
		return nil, reject("The zip file is damaged and cannot be opened.")
	}
	if len(archive.File) > maxArchiveEntries {
		return nil, reject("The zip has far more files than a PC Doctor run contains.")
	}
	// Files at the top level or inside one folder. The shallower copy wins.
	type pick struct {
		file  *zip.File
		depth int
	}
	chosen := map[string]pick{}
	for _, file := range archive.File {
		// A folder only by its name, as ZipInfo.is_dir: Go's IsDir also
		// trusts the entry's attributes, which an upload can set on a file.
		if strings.HasSuffix(file.Name, "/") {
			continue
		}
		name, depth := splitName(file.Name)
		if !runFiles[name] || depth > 2 {
			continue
		}
		if previous, seen := chosen[name]; !seen || depth < previous.depth {
			chosen[name] = pick{file, depth}
		}
	}
	if len(chosen) == 0 {
		return nil, reject("No PC Doctor files were found in this zip (expected manifest.json, specs.json, events.json, ...).")
	}
	tooBig := reject("The run unpacks to more than %d MB, which is over the limit.", maxUnpacked/(1024*1024))
	// The size first, then the password, in the order ingest.py checks.
	var declared uint64
	for _, p := range chosen {
		declared += p.file.UncompressedSize64
	}
	if declared > uint64(maxUnpacked) {
		return nil, tooBig
	}
	for _, p := range chosen {
		if p.file.Flags&0x1 != 0 {
			return nil, reject("The zip is password-protected.")
		}
	}
	names := make([]string, 0, len(chosen))
	for name := range chosen {
		names = append(names, name)
	}
	sort.Strings(names)
	var written int64
	for _, name := range names {
		reader, err := chosen[name].file.Open()
		if err != nil {
			return nil, reject("The zip file is damaged and cannot be opened.")
		}
		entry, err := writer.Create(name)
		if err != nil {
			reader.Close()
			return nil, err
		}
		// Copy one byte past what is left of the budget to notice an overrun:
		// the size a zip declares can lie.
		copied, err := io.Copy(entry, io.LimitReader(reader, maxUnpacked-written+1))
		reader.Close()
		written += copied
		if written > maxUnpacked {
			return nil, tooBig
		}
		if err != nil {
			return nil, reject("The zip file is damaged and cannot be opened.")
		}
	}
	if err := writer.Close(); err != nil {
		return nil, err
	}
	return names, nil
}
