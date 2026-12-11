package main

import (
	"context"
	"encoding/json"
	"errors"
	"runtime"
	"strings"
	"testing"

	"github.com/shirou/gopsutil/v4/mem"
)

func TestParseMemoryPressureLevel(t *testing.T) {
	// kern.memorystatus_vm_pressure_level reports the dispatch levels.
	for _, tc := range []struct{ out, want string }{
		{"1\n", "normal"},
		{"2\n", "warn"},
		{"4\n", "critical"},
	} {
		if got := parseMemoryPressureLevel(tc.out); got != tc.want {
			t.Fatalf("level %q: expected %q, got %q", tc.out, tc.want, got)
		}
	}

	// An empty read, an undefined level, or the summary line memory_pressure
	// prints reports nothing rather than a guessed level.
	for _, out := range []string{"", "0\n", "3\n", "normal\n", "System-wide memory free percentage: 86%\n"} {
		if got := parseMemoryPressureLevel(out); got != "" {
			t.Fatalf("unusable output %q: expected no level, got %q", out, got)
		}
	}
}

func TestGetMemoryPressureReadsKernelLevel(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("memory pressure is a macOS probe")
	}
	origRunCmd := runCmd
	t.Cleanup(func() { runCmd = origRunCmd })

	// memory_pressure never names the level, so only the sysctl can answer
	// (#1963). It runs by absolute path because PATH may leave out /usr/sbin
	// (#1804).
	runCmd = func(_ context.Context, name string, args ...string) (string, error) {
		if name == "/usr/sbin/sysctl" && strings.Join(args, " ") == "-n kern.memorystatus_vm_pressure_level" {
			return "2\n", nil
		}
		return "System-wide memory free percentage: 86%\n", nil
	}
	if got := getMemoryPressure(); got != "warn" {
		t.Fatalf("expected warn from the kernel level, got %q", got)
	}

	runCmd = func(context.Context, string, ...string) (string, error) {
		return "", errors.New("sysctl unavailable")
	}
	if got := getMemoryPressure(); got != "" {
		t.Fatalf("a failed read must report no level, got %q", got)
	}
}

func TestCollectMemoryDistinguishesSwapUnavailableFromNoSwap(t *testing.T) {
	origSwap := collectSwapFunc
	t.Cleanup(func() { collectSwapFunc = origSwap })

	// A failed swap probe publishes zero bytes but must read as unavailable,
	// not as a configured-but-empty swap table.
	collectSwapFunc = func() (*mem.SwapMemoryStat, error) {
		return nil, errors.New("swap probe unavailable")
	}
	status, err := collectMemoryWithOptions(false)
	if err != nil {
		t.Skipf("virtual memory probe unavailable in this environment: %v", err)
	}
	if status.SwapAvailable == nil || *status.SwapAvailable {
		t.Fatalf("failed swap probe: marker = %v, want false", status.SwapAvailable)
	}
	if status.SwapUsed != 0 || status.SwapTotal != 0 {
		t.Fatalf("failed swap probe: bytes = %d/%d, want zeros", status.SwapUsed, status.SwapTotal)
	}

	// A successful probe marks availability true and keeps the real bytes.
	collectSwapFunc = func() (*mem.SwapMemoryStat, error) {
		return &mem.SwapMemoryStat{Total: 2 << 30, Used: 512 << 20}, nil
	}
	status, err = collectMemoryWithOptions(false)
	if err != nil {
		t.Fatalf("collectMemoryWithOptions error = %v", err)
	}
	if status.SwapAvailable == nil || !*status.SwapAvailable {
		t.Fatalf("successful swap probe: marker = %v, want true", status.SwapAvailable)
	}
	if status.SwapUsed != 512<<20 || status.SwapTotal != 2<<30 {
		t.Fatalf("swap bytes = %d/%d, want %d/%d", status.SwapUsed, status.SwapTotal, 512<<20, 2<<30)
	}
}

func TestMemorySwapAvailabilityJSONRoundTrip(t *testing.T) {
	available := true
	payload, err := json.Marshal(MemoryStatus{
		SwapUsed:      1 << 30,
		SwapTotal:     2 << 30,
		SwapAvailable: &available,
	})
	if err != nil {
		t.Fatalf("marshal error = %v", err)
	}
	if !strings.Contains(string(payload), `"swap_available":true`) {
		t.Fatalf("available marker missing from payload: %s", payload)
	}

	// An unclassified sample omits the marker; older consumers and older
	// schemas must decode it as nil (unknown), never as true.
	legacy := `{"used":0,"total":0,"available":0,"used_percent":0,"swap_used":0,"swap_total":0,"cached":0,"pressure":""}`
	var decoded MemoryStatus
	if err := json.Unmarshal([]byte(legacy), &decoded); err != nil {
		t.Fatalf("legacy decode error = %v", err)
	}
	if decoded.SwapAvailable != nil {
		t.Fatalf("legacy schema marker = %v, want nil", decoded.SwapAvailable)
	}

	omitted, err := json.Marshal(MemoryStatus{SwapUsed: 0, SwapTotal: 0})
	if err != nil {
		t.Fatalf("marshal error = %v", err)
	}
	if strings.Contains(string(omitted), "swap_available") {
		t.Fatalf("nil marker must be omitted: %s", omitted)
	}
}
