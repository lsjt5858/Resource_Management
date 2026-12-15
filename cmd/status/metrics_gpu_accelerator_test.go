package main

import "testing"

// F045 · Internal IOAccelerator PerformanceStatistics parser fixtures.
// Values below are representative, not locked machine readings: utilization
// moves every second. Renderer/Tiler are pipeline stages and are never summed
// into Device.

func TestParseIOAcceleratorGPUStatsRetainsPresentFields(t *testing.T) {
	out := `
      "IONameMatched" = "gpu,t6000"
      "PerformanceStatistics" = {"In use system memory (driver)"=0,"Alloc system memory"=6143016960,"Tiler Utilization %"=80,"Renderer Utilization %"=79,"Device Utilization %"=80,"In use system memory"=695009280}
`
	stats := parseIOAcceleratorGPUStats(out)
	if len(stats) != 1 {
		t.Fatalf("stats = %d, want 1", len(stats))
	}
	s := stats[0]
	if !s.deviceUtilizationOK || s.deviceUtilizationPct != 80 {
		t.Errorf("device = %v/%v", s.deviceUtilizationPct, s.deviceUtilizationOK)
	}
	if !s.rendererUtilizationOK || s.rendererUtilizationPct != 79 {
		t.Errorf("renderer = %v/%v", s.rendererUtilizationPct, s.rendererUtilizationOK)
	}
	if !s.tilerUtilizationOK || s.tilerUtilizationPct != 80 {
		t.Errorf("tiler = %v/%v", s.tilerUtilizationPct, s.tilerUtilizationOK)
	}
	if !s.inUseMemoryOK || s.inUseMemoryBytes != 695009280 {
		t.Errorf("in-use memory = %v/%v", s.inUseMemoryBytes, s.inUseMemoryOK)
	}
	if !s.allocatedMemoryOK || s.allocatedMemoryBytes != 6143016960 {
		t.Errorf("allocated memory = %v/%v", s.allocatedMemoryBytes, s.allocatedMemoryOK)
	}
}

func TestParseIOAcceleratorGPUStatsMissingFieldsStayAbsent(t *testing.T) {
	out := `"PerformanceStatistics" = {"Alloc system memory"=1024}`
	stats := parseIOAcceleratorGPUStats(out)
	if len(stats) != 1 {
		t.Fatalf("stats = %d, want 1", len(stats))
	}
	s := stats[0]
	if s.deviceUtilizationOK || s.rendererUtilizationOK || s.tilerUtilizationOK || s.inUseMemoryOK {
		t.Errorf("absent readings leaked OK flags: %+v", s)
	}
	if !s.allocatedMemoryOK || s.allocatedMemoryBytes != 1024 {
		t.Errorf("allocated = %v/%v", s.allocatedMemoryBytes, s.allocatedMemoryOK)
	}
}

func TestParseIOAcceleratorGPUStatsOutOfRangeUtilizationRejected(t *testing.T) {
	out := `"PerformanceStatistics" = {"Device Utilization %"=120,"Tiler Utilization %"=-4,"Renderer Utilization %"=55}`
	stats := parseIOAcceleratorGPUStats(out)
	if len(stats) != 1 {
		t.Fatalf("stats = %d, want 1", len(stats))
	}
	s := stats[0]
	if s.deviceUtilizationOK || s.tilerUtilizationOK {
		t.Errorf("out-of-range utilization accepted: device=%v tiler=%v", s.deviceUtilizationOK, s.tilerUtilizationOK)
	}
	if !s.rendererUtilizationOK || s.rendererUtilizationPct != 55 {
		t.Errorf("renderer = %v/%v", s.rendererUtilizationPct, s.rendererUtilizationOK)
	}
}

func TestParseIOAcceleratorGPUStatsNoEntry(t *testing.T) {
	if stats := parseIOAcceleratorGPUStats(`"IONameMatched" = "gpu,t6000"`); len(stats) != 0 {
		t.Fatalf("stats = %d, want 0", len(stats))
	}
}

func TestParseIOAcceleratorGPUStatsParsesMultipleEntries(t *testing.T) {
	out := "" +
		`"PerformanceStatistics" = {"Device Utilization %"=30}` + "\n" +
		`"PerformanceStatistics" = {"Device Utilization %"=40,"Renderer Utilization %"=41}`
	stats := parseIOAcceleratorGPUStats(out)
	if len(stats) != 2 {
		t.Fatalf("stats = %d, want 2", len(stats))
	}
	if stats[0].deviceUtilizationPct != 30 || stats[1].deviceUtilizationPct != 40 {
		t.Errorf("per-entry utilization = %+v", stats)
	}
}

func TestUint64ReadingRejectsFractionOverflowAndSign(t *testing.T) {
	if v, ok := uint64Reading("1.9"); ok {
		t.Errorf("fractional bytes accepted = %v", v)
	}
	if v, ok := uint64Reading("18446744073709551616"); ok {
		t.Errorf("overflow accepted = %v", v)
	}
	if v, ok := uint64Reading("-1"); ok {
		t.Errorf("negative accepted = %v", v)
	}
	if v, ok := uint64Reading("2048junk"); ok {
		t.Errorf("junk suffix accepted = %v", v)
	}
	if v, ok := uint64Reading("2048"); !ok || v != 2048 {
		t.Errorf("whole bytes = %v/%v", v, ok)
	}
}
