package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"math"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/shirou/gopsutil/v4/cpu"
	"github.com/shirou/gopsutil/v4/host"
	"github.com/shirou/gopsutil/v4/load"
)

func TestCPUUsageEvidenceFast(t *testing.T) {
	setCPUCommandFixture(t, func(name string) (string, error) {
		t.Fatalf("fast collection attempted %s", name)
		return "", nil
	})
	probeErr := errors.New("native sampling failed")
	for _, tc := range []struct {
		name       string
		values     []float64
		err        error
		countErr   error
		wantSource cpuUsageSource
		wantUsage  float64
		wantCores  []float64
		estimated  bool
	}{
		{name: "measured idle", values: []float64{0, 0}, wantSource: cpuUsageNative, wantCores: []float64{0, 0}},
		{name: "measured usage", values: []float64{20, 60}, wantSource: cpuUsageNative, wantUsage: 40, wantCores: []float64{20, 60}},
		{name: "count failure is independent", values: []float64{20, 60}, countErr: probeErr, wantSource: cpuUsageNative, wantUsage: 40, wantCores: []float64{20, 60}},
		{name: "empty", estimated: true, wantCores: []float64{0, 0}},
		{name: "data with an error", values: []float64{20, 60}, err: probeErr, estimated: true, wantCores: []float64{0, 0}},
		{name: "incomplete core coverage", values: []float64{40}, wantUsage: 40, wantCores: []float64{40}},
		{name: "out of range values averaging to zero", values: []float64{-10, 10}, wantCores: []float64{-10, 10}},
		{name: "non-finite value", values: []float64{0, math.NaN()}, wantUsage: math.NaN()},
	} {
		t.Run(tc.name, func(t *testing.T) {
			probes := cpuEvidenceFixture(t, tc.values, tc.err)
			if tc.countErr != nil {
				probes.counts = func(bool) (int, error) { return 2, tc.countErr }
			}
			got, err := collectCPUFromProbes(false, probes)
			assertCPUUsage(t, got, err, tc.wantSource, tc.wantUsage, tc.estimated)
			if tc.wantCores != nil && !slices.Equal(got.PerCore, tc.wantCores) {
				t.Fatalf("per-core values = %v, want %v", got.PerCore, tc.wantCores)
			}
			if got.CoreCount <= 0 || got.LogicalCPU <= 0 {
				t.Fatal("CPU usage evidence must be independent of the known core counts")
			}
		})
	}
}

func TestCPUUsageEvidenceFullNative(t *testing.T) {
	setCPUCommandFixture(t, func(name string) (string, error) {
		if name != "/usr/sbin/sysctl" {
			t.Fatalf("unexpected command %s", name)
		}
		return "", errors.New("topology unavailable")
	})
	sampleErr := errors.New("times probe failed")
	for _, tc := range []struct {
		name       string
		after      []cpu.TimesStat
		err        error
		wantSource cpuUsageSource
		wantUsage  float64
	}{
		{"idle with a parked core", []cpu.TimesStat{{CPU: "cpu0", User: 5, Idle: 5}, {CPU: "cpu1", User: 5, Idle: 6}}, nil, cpuUsageNative, 0},
		{"counter reset clamped to zero", []cpu.TimesStat{{CPU: "cpu0", User: 4, Idle: 5}, {CPU: "cpu1", User: 5, Idle: 6}}, nil, cpuUsageUnavailable, 0},
		{"CPU identity changed between reads", []cpu.TimesStat{{CPU: "cpu2", User: 5, Idle: 5}, {CPU: "cpu1", User: 5, Idle: 6}}, nil, cpuUsageUnavailable, 0},
		{"partial data with an error uses native percent", []cpu.TimesStat{{CPU: "cpu0", User: 5, Idle: 5}}, sampleErr, cpuUsageNative, 40},
		{"mismatched snapshots use native percent", []cpu.TimesStat{{CPU: "cpu0", User: 5, Idle: 5}}, nil, cpuUsageNative, 40},
	} {
		t.Run(tc.name, func(t *testing.T) {
			probes := cpuEvidenceFixture(t, []float64{20, 60}, nil)
			got, err := collectCPUFromProbes(true, withCPUTimeFixture(t, probes, tc.after, tc.err))
			assertCPUUsage(t, got, err, tc.wantSource, tc.wantUsage, false)
		})
	}
}

func TestCPUUsageEvidenceFullPSFallback(t *testing.T) {
	psErr := errors.New("ps exited nonzero")
	nativeErr := errors.New("native sampling failed")
	for _, tc := range []struct {
		name, stdout string
		commandErr   error
		nativeErr    error
		wantErr      error
		wantSource   cpuUsageSource
		wantUsage    float64
	}{
		{name: "usable total with estimated cores", stdout: "%CPU\n30.0\n50.0\n", wantSource: cpuUsagePS, wantUsage: 40},
		{name: "measured zero with estimated cores", stdout: "%CPU\n0.0\n", nativeErr: nativeErr, wantSource: cpuUsagePS},
		{name: "valid multicore total is capped", stdout: "%CPU\n300.0\n", wantSource: cpuUsagePS, wantUsage: 100},
		{name: "no data rows", stdout: "%CPU\n"},
		{name: "incomplete total retains old numeric result", stdout: "%CPU\n20.0\n?\n", wantUsage: 10},
		{name: "negative reading clamped to zero", stdout: "%CPU\n-5.0\n"},
		{name: "infinite reading capped at 100", stdout: "%CPU\n+Inf\n", wantUsage: 100},
		{name: "non-finite accumulated total", stdout: "%CPU\n1e308\n1e308\n", wantUsage: 100},
		{name: "failed command with partial stdout", stdout: "%CPU\n0.0\n", commandErr: psErr, wantErr: psErr},
		{name: "native error takes precedence", commandErr: psErr, nativeErr: nativeErr, wantErr: nativeErr},
		{name: "truncated scan", stdout: "%CPU\n20.0\n" + strings.Repeat("x", 70_000) + "\n", nativeErr: nativeErr, wantErr: nativeErr},
	} {
		t.Run(tc.name, func(t *testing.T) {
			setCPUCommandFixture(t, func(name string) (string, error) {
				if name == "ps" {
					return tc.stdout, tc.commandErr
				}
				return "", errors.New("topology unavailable")
			})
			probes := cpuEvidenceFixture(t, nil, tc.nativeErr)
			got, err := collectCPUFromProbes(true, withCPUTimeFixture(t, probes, nil, nativeErr))
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) || !reflect.DeepEqual(got, CPUStatus{}) {
					t.Fatalf("failed collection should return the original error and an empty CPU status: %v", err)
				}
				return
			}
			assertCPUUsage(t, got, err, tc.wantSource, tc.wantUsage, true)
			if !slices.Equal(got.PerCore, []float64{tc.wantUsage, tc.wantUsage}) {
				t.Fatalf("estimated cores = %v, want two copies of %v", got.PerCore, tc.wantUsage)
			}
		})
	}
}

func TestCPUUsageEvidenceStaysInternalOnSnapshots(t *testing.T) {
	setCPUCommandFixture(t, func(name string) (string, error) {
		if name == "ps" {
			return "%CPU\n0.0\n", nil
		}
		return "", errors.New("topology unavailable")
	})
	collector := NewCollector(ProcessWatchOptions{})
	collector.hasEnrichment = true
	collector.enrichment = snapshotEnrichment{cpuPCores: 1, cpuECores: 1}
	nativeErr := errors.New("native usage unavailable")
	probes := cpuEvidenceFixture(t, nil, nativeErr)
	fastCPU, fastErr := collectCPUFromProbes(false, probes)
	psCPU, psErr := collectCPUFromProbes(true, withCPUTimeFixture(t, probes, nil, nativeErr))
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	fast := collector.snapshotFromMetrics(now, &host.InfoStat{}, collectedMetrics{cpuStats: fastCPU})
	ps := collector.snapshotFromMetrics(now, &host.InfoStat{}, collectedMetrics{cpuStats: psCPU})
	collector.applyEnrichment(&fast, false)
	collector.applyEnrichment(&ps, false)
	assertCPUUsage(t, fast.CPU, fastErr, cpuUsageUnavailable, 0, true)
	assertCPUUsage(t, ps.CPU, psErr, cpuUsagePS, 0, true)
	fastJSON, err := json.Marshal(fast)
	if err != nil {
		t.Fatal(err)
	}
	psJSON, err := json.Marshal(ps)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(fastJSON, psJSON) {
		t.Fatal("internal evidence changed the existing snapshot JSON")
	}
}

func cpuEvidenceFixture(t *testing.T, values []float64, err error) cpuProbes {
	t.Helper()
	return cpuProbes{
		counts: func(bool) (int, error) { return 2, nil },
		percent: func(interval time.Duration, perCPU bool) ([]float64, error) {
			if interval != 0 || !perCPU {
				t.Fatalf("unexpected CPU percent probe: %v, perCPU=%v", interval, perCPU)
			}
			return values, err
		},
		times: func(bool) ([]cpu.TimesStat, error) {
			t.Fatal("unexpected slow CPU times probe")
			return nil, nil
		},
		loadAvg: func() (*load.AvgStat, error) { return &load.AvgStat{Load1: 1}, nil },
	}
}

func withCPUTimeFixture(t *testing.T, probes cpuProbes, after []cpu.TimesStat, err error) cpuProbes {
	t.Helper()
	calls := 0
	probes.times = func(perCPU bool) ([]cpu.TimesStat, error) {
		calls++
		if !perCPU || calls > 2 {
			t.Fatalf("unexpected CPU times probe %d, perCPU=%v", calls, perCPU)
		}
		if after == nil && err != nil {
			return nil, err
		}
		if calls == 1 {
			return []cpu.TimesStat{{CPU: "cpu0", User: 5, Idle: 5}, {CPU: "cpu1", User: 5, Idle: 5}}, nil
		}
		return after, err
	}
	return probes
}

func setCPUCommandFixture(t *testing.T, fixture func(name string) (string, error)) {
	t.Helper()
	originalRunCmd := runCmd
	t.Cleanup(func() { runCmd = originalRunCmd })
	runCmd = func(_ context.Context, name string, args ...string) (string, error) {
		if name == "ps" && !slices.Equal(args, []string{"-Aceo", "pcpu"}) {
			t.Fatalf("unexpected ps arguments: %v", args)
		}
		return fixture(name)
	}
}

func assertCPUUsage(t *testing.T, got CPUStatus, err error, source cpuUsageSource, usage float64, estimated bool) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
	sameUsage := got.Usage == usage || (math.IsNaN(got.Usage) && math.IsNaN(usage))
	if !sameUsage || got.PerCoreEstimated != estimated {
		t.Errorf("usage = %v, estimated = %v; want %v, %v", got.Usage, got.PerCoreEstimated, usage, estimated)
	}
	if got.usageSource != source {
		t.Errorf("usage evidence = %v, want %v", got.usageSource, source)
	}
}
