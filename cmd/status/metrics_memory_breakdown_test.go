package main

import "testing"

func TestMemoryBreakdownValidatesCountersIndependently(t *testing.T) {
	const header = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
	const total = 1 << 30
	cases := []struct {
		name, body string
		wire, app  int64 // -1 means unknown; zero is a real value.
	}{
		{"samples", "Pages wired down: 3.\nAnonymous pages: 5.\nPages stored in compressor: 100.", 49152, 81920},
		{"zero", "Pages wired down: 0.\nAnonymous pages: 0.", 0, 0},
		{"missing", "Anonymous pages: 2.", -1, 32768},
		{"bad literal", "Pages wired down: -3.\nAnonymous pages: 2.", -1, 32768},
		{"duplicated", "Pages wired down: 2.\nPages wired down: 3.\nAnonymous pages: 1.", -1, 16384},
		{"overflow", "Pages wired down: 2.\nAnonymous pages: 18446744073709551615.", 32768, -1},
		{"exceeds physical", "Pages wired down: 65537.\nAnonymous pages: 2.", -1, 32768},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			a, b := memoryBreakdown(parseVMStatSample(header+c.body), total)
			check := func(got *uint64, want int64) {
				if want == -1 && got != nil || want >= 0 && (got == nil || *got != uint64(want)) {
					t.Errorf("counter = %v; expected %d (-1 = unknown)", got, want)
				}
			}
			check(a, c.wire)
			check(b, c.app)
		})
	}
	for _, sample := range []*vmStatSample{nil, parseVMStatSample("bad header\nPages wired down: 3.\nAnonymous pages: 4.")} {
		if a, b := memoryBreakdown(sample, total); a != nil || b != nil {
			t.Fatal("unavailable sample yielded bytes")
		}
	}
}
