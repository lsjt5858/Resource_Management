package main

import "testing"

func TestF046ConflictingOrLookalikeCompressorCountersStayUnknown(t *testing.T) {
	const header = "Mach Virtual Memory Statistics: (page size of 4096 bytes)\n"
	for _, tc := range []struct{ lines, status string }{
		{"Not Pages occupied by compressor: 1.\n", compressionStatusMissing},
		{"Pages occupied by compressor: 5.\nPages occupied by compressor: invalid.\n", compressionStatusUnavailable},
		{"Pages occupied by compressor: 1.\nPages occupied by compressor: 0.\nPages occupied by compressor: 7.\n", compressionStatusUnavailable},
	} {
		if b, s := compressedFromSample(parseVMStatSample(header + tc.lines)); b != nil || s != tc.status {
			t.Fatalf("ambiguous/missing counters marked %v instead of %v", s, tc.status)
		}
	}
}
