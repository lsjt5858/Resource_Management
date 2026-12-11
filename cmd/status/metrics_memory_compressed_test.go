package main

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"runtime"
	"strings"
	"testing"
)

const testVMStatSample = `Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                3813.
Pages active:                            445837.
Pages inactive:                          442888.
Pages wired down:                        236413.
File-backed pages:                       312157.
Pages stored in compressor:             3728013.
Pages occupied by compressor:             923907.
`

func TestCompressedFootprintUsesOccupiedPagesNotStored(t *testing.T) {
	sample := parseVMStatSample(testVMStatSample)
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusOK {
		t.Fatalf("status = %q, want %q", status, compressionStatusOK)
	}
	want := uint64(923907) * 16384
	if bytes == nil || *bytes != want {
		t.Fatalf("bytes = %v, want %d", bytes, want)
	}
	// The stored (uncompressed logical) count must not leak into the footprint.
	stored := uint64(3728013) * 16384
	if *bytes == stored {
		t.Fatal("compressed footprint used the stored/uncompressed count")
	}
}

func TestCompressedVerifiedZeroIsNonNullZero(t *testing.T) {
	sample := parseVMStatSample(`Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages occupied by compressor:             0.
`)
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusOK {
		t.Fatalf("status = %q, want ok", status)
	}
	if bytes == nil || *bytes != 0 {
		t.Fatalf("verified zero: bytes = %v, want non-nil 0", bytes)
	}
}

func TestCompressedMissingCounterStaysUnknown(t *testing.T) {
	sample := parseVMStatSample(`Mach Virtual Memory Statistics: (page size of 16384 bytes)
File-backed pages:                       312157.
`)
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusMissing || bytes != nil {
		t.Fatalf("status = %q bytes = %v, want missing/nil", status, bytes)
	}
}

func TestCompressedMalformedPresentLineIsUnavailableNotMissing(t *testing.T) {
	// The compressor line is present but its counter is unreadable: this must
	// report unavailable (failed probe), not missing.
	sample := parseVMStatSample(`Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages occupied by compressor:             not-a-number.
`)
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusUnavailable || bytes != nil {
		t.Fatalf("status = %q bytes = %v, want unavailable/nil", status, bytes)
	}
}

func TestCompressedUnavailableWhenPageSizeUntrustworthy(t *testing.T) {
	// No page size line, and no fallback constant may be assumed.
	sample := parseVMStatSample(`Pages occupied by compressor:             923907.
`)
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusUnavailable || bytes != nil {
		t.Fatalf("status = %q bytes = %v, want unavailable/nil", status, bytes)
	}

	bad := parseVMStatSample(`Mach Virtual Memory Statistics: (page size of 0 bytes)
Pages occupied by compressor:             923907.
`)
	if _, status := compressedFromSample(bad); status != compressionStatusUnavailable {
		t.Fatalf("zero page size: status = %q, want unavailable", status)
	}
}

func TestCompressedOverflowStaysUnknown(t *testing.T) {
	pages := uint64(math.MaxUint64)/16384 + 1
	sample := &vmStatSample{pageSize: 16384, compressorPages: pages, pageSizeOK: true, compressorPresent: true, compressorOK: true}
	bytes, status := compressedFromSample(sample)
	if status != compressionStatusOverflow || bytes != nil {
		t.Fatalf("status = %q bytes = %v, want overflow/nil", status, bytes)
	}
}

func TestCompressedNilSampleIsUnavailable(t *testing.T) {
	bytes, status := compressedFromSample(nil)
	if status != compressionStatusUnavailable || bytes != nil {
		t.Fatalf("status = %q bytes = %v, want unavailable/nil", status, bytes)
	}
}

func TestFileBackedUsesSharedSampleWithoutConstantFallback(t *testing.T) {
	sample := parseVMStatSample(testVMStatSample)
	if got := fileBackedFromSample(sample); got != uint64(312157)*16384 {
		t.Fatalf("file-backed bytes = %d", got)
	}
	if fileBackedFromSample(nil) != 0 {
		t.Fatal("nil sample must report zero cache, not a guessed constant")
	}
}

func TestReadVMStatSampleCompressedProbe(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("vm_stat probe is a macOS source")
	}
	origRunCmd := runCmd
	t.Cleanup(func() { runCmd = origRunCmd })

	var gotName string
	runCmd = func(_ context.Context, name string, args ...string) (string, error) {
		gotName = name
		if name != "/usr/bin/vm_stat" {
			return "", errors.New("unexpected command")
		}
		return testVMStatSample, nil
	}
	bytes, status := compressedFromSample(readVMStatSample())
	if gotName != "/usr/bin/vm_stat" {
		t.Fatalf("vm_stat invoked as %q, want absolute /usr/bin/vm_stat", gotName)
	}
	if status != compressionStatusOK || bytes == nil {
		t.Fatalf("probe sample: bytes = %v status = %q", bytes, status)
	}

	runCmd = func(context.Context, string, ...string) (string, error) {
		return "", errors.New("vm_stat unavailable")
	}
	if bytes, status := compressedFromSample(readVMStatSample()); status != compressionStatusUnavailable || bytes != nil {
		t.Fatalf("failed probe: bytes = %v status = %q, want unavailable/nil", bytes, status)
	}
}

func TestMemoryCompressionJSONRoundTrip(t *testing.T) {
	// A verified zero is a non-nil zero pointer and must survive serialization;
	// a nil sample omits both fields so legacy consumers decode as unknown.
	zero := uint64(0)
	payload, err := json.Marshal(MemoryStatus{
		CompressedBytes:   &zero,
		CompressionStatus: compressionStatusOK,
	})
	if err != nil {
		t.Fatalf("marshal error = %v", err)
	}
	if !strings.Contains(string(payload), `"compressed_bytes":0`) {
		t.Fatalf("verified zero lost in payload: %s", payload)
	}
	if !strings.Contains(string(payload), `"compression_status":"ok"`) {
		t.Fatalf("status marker missing: %s", payload)
	}

	var decoded MemoryStatus
	if err := json.Unmarshal(payload, &decoded); err != nil {
		t.Fatalf("round-trip decode error = %v", err)
	}
	if decoded.CompressedBytes == nil || *decoded.CompressedBytes != 0 {
		t.Fatalf("round-trip zero = %v, want non-nil 0", decoded.CompressedBytes)
	}
	if decoded.CompressionStatus != compressionStatusOK {
		t.Fatalf("round-trip status = %q", decoded.CompressionStatus)
	}

	omitted, err := json.Marshal(MemoryStatus{})
	if err != nil {
		t.Fatalf("marshal error = %v", err)
	}
	if strings.Contains(string(omitted), "compressed") {
		t.Fatalf("nil/empty marker must be omitted: %s", omitted)
	}

	legacy := `{"used":0,"total":0,"available":0,"used_percent":0,"cached":0,"pressure":""}`
	var legacyDecoded MemoryStatus
	if err := json.Unmarshal([]byte(legacy), &legacyDecoded); err != nil {
		t.Fatalf("legacy decode error = %v", err)
	}
	if legacyDecoded.CompressedBytes != nil || legacyDecoded.CompressionStatus != "" {
		t.Fatalf("legacy schema bytes = %v status = %q, want nil/empty",
			legacyDecoded.CompressedBytes, legacyDecoded.CompressionStatus)
	}
}
