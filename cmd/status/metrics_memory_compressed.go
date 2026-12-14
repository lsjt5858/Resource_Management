package main

import (
	"context"
	"math"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// Compression sample statuses. CompressedBytes is non-nil only for
// compressionStatusOK; a verified zero is a non-nil zero pointer, every other
// branch leaves the bytes unknown. The vocabulary is shared with the desktop
// Snapshot.Memory.compression_status contract.
const (
	compressionStatusOK          = "ok"
	compressionStatusUnavailable = "unavailable" // probe failed, output unreadable, page size untrustworthy
	compressionStatusMissing     = "missing"     // compressor counter line absent
	compressionStatusOverflow    = "overflow"    // pages × page size overflows uint64
)

// vmStatSample holds the counters parsed from one vm_stat invocation. The
// slow path reads vm_stat once and shares it between the file-backed cache
// estimate and the compressed footprint; no second subprocess is spawned.
type vmStatSample struct {
	pageSize          uint64
	fileBackedPages   uint64
	compressorPages   uint64
	pageSizeOK        bool
	compressorPresent bool // compressor counter line exists in the output
	compressorOK      bool // that line's counter parsed successfully
	wired, anonymous  vmPageCounter
}

type vmPageCounter struct {
	pages uint64
	seen  bool
	valid bool
}

func (c *vmPageCounter) read(line string) {
	if c.seen {
		c.valid = false
		return
	}
	c.seen = true
	c.pages, c.valid = parseVMStatCounter(line)
}

func (c vmPageCounter) bytes(sample *vmStatSample, total uint64) *uint64 {
	if !sample.pageSizeOK || !c.valid || total == 0 {
		return nil
	}
	value, overflow := pagesToBytes(c.pages, sample.pageSize)
	if overflow || value > total {
		return nil
	}
	return &value
}

func memoryBreakdown(sample *vmStatSample, total uint64) (wired, appEstimate *uint64) {
	if sample == nil {
		return nil, nil
	}
	// Anonymous pages are a resident proxy, not Activity Monitor's app attribution.
	// Never infer app memory by subtracting counters from the system's used total.
	return sample.wired.bytes(sample, total), sample.anonymous.bytes(sample, total)
}

// readVMStatSample performs the single slow-path vm_stat read. It returns nil
// on a non-darwin host, a failed command, or an unreadable output; callers
// then treat the sample as unavailable rather than falling back to a constant
// page size. The absolute path is used because PATH may leave out /usr/bin.
func readVMStatSample() *vmStatSample {
	if runtime.GOOS != "darwin" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	out, err := runCmd(ctx, "/usr/bin/vm_stat")
	if err != nil {
		return nil
	}
	return parseVMStatSample(out)
}

func parseVMStatSample(out string) *vmStatSample {
	sample := &vmStatSample{}
	firstLine := true
	for line := range strings.Lines(out) {
		if firstLine {
			firstLine = false
			if size, ok := parseVMStatPageSize(line); ok {
				sample.pageSize, sample.pageSizeOK = size, true
			}
			continue
		}
		key, _, _ := strings.Cut(line, ":")
		switch strings.TrimSpace(key) {
		case "File-backed pages":
			sample.fileBackedPages, _ = parseVMStatCounter(line)
		case "Pages wired down":
			sample.wired.read(line)
		case "Anonymous pages":
			sample.anonymous.read(line)
		case "Pages occupied by compressor":
			// A duplicated counter is ambiguous, including when the second
			// value cannot be parsed. Do not retain a previously valid value.
			if sample.compressorPresent {
				sample.compressorOK = false
				continue
			}
			// Footprint: pages the compressed pager occupies to hold the
			// compressed data (HOST_VM_INFO64.compressor_page_count). The line
			// is marked present even when its counter is malformed: a present
			// but unreadable line is an unavailable sample, not a missing field.
			sample.compressorPresent = true
			if pages, ok := parseVMStatCounter(line); ok {
				sample.compressorPages, sample.compressorOK = pages, true
			}
		}
		// "Pages stored in compressor" maps to
		// total_uncompressed_pages_in_compressor: the uncompressed logical
		// count held in the compressor, not the resident footprint. It is
		// deliberately never counted here.
	}
	return sample
}

func parseVMStatPageSize(line string) (uint64, bool) {
	if !strings.Contains(line, "page size of") {
		return 0, false
	}
	_, after, found := strings.Cut(line, "page size of ")
	if !found {
		return 0, false
	}
	before, _, found := strings.Cut(after, " bytes")
	if !found {
		return 0, false
	}
	size, err := strconv.ParseUint(strings.TrimSpace(before), 10, 64)
	if err != nil || size == 0 {
		return 0, false
	}
	return size, true
}

func parseVMStatCounter(line string) (uint64, bool) {
	_, after, found := strings.Cut(line, ":")
	if !found {
		return 0, false
	}
	numStr := strings.TrimSuffix(strings.TrimSpace(after), ".")
	pages, err := strconv.ParseUint(numStr, 10, 64)
	if err != nil {
		return 0, false
	}
	return pages, true
}

// pagesToBytes multiplies a page count by the kernel page size. The second
// return is true on overflow; a zero page count is a verified zero, not an
// overflow.
func pagesToBytes(pages, pageSize uint64) (uint64, bool) {
	if pages == 0 {
		return 0, false
	}
	if pageSize == 0 || pages > math.MaxUint64/pageSize {
		return 0, true
	}
	return pages * pageSize, false
}

// compressedFromSample derives the compressed footprint from a shared
// vm_stat sample. Bytes are non-nil only with compressionStatusOK.
func compressedFromSample(sample *vmStatSample) (*uint64, string) {
	if sample == nil || !sample.pageSizeOK {
		return nil, compressionStatusUnavailable
	}
	if !sample.compressorPresent {
		return nil, compressionStatusMissing
	}
	if !sample.compressorOK {
		// The counter line exists but its number is unreadable; this is a
		// failed/unavailable sample, not a missing field.
		return nil, compressionStatusUnavailable
	}
	bytes, overflow := pagesToBytes(sample.compressorPages, sample.pageSize)
	if overflow {
		return nil, compressionStatusOverflow
	}
	return &bytes, compressionStatusOK
}

// fileBackedFromSample derives the reclaimable file-backed estimate from the
// same sample. Overflow and unreadable inputs report zero, matching the
// previous conservative cache behavior.
func fileBackedFromSample(sample *vmStatSample) uint64 {
	if sample == nil || !sample.pageSizeOK {
		return 0
	}
	bytes, overflow := pagesToBytes(sample.fileBackedPages, sample.pageSize)
	if overflow {
		return 0
	}
	return bytes
}
