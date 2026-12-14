package main

import (
	"context"
	"runtime"
	"strings"
	"time"

	"github.com/shirou/gopsutil/v4/mem"
)

func collectMemory() (MemoryStatus, error) {
	return collectMemoryWithOptions(true)
}

func collectMemoryFast() (MemoryStatus, error) {
	return collectMemoryWithOptions(false)
}

// collectSwapFunc is indirection so tests can fixture an unavailable swap
// probe; a failed read must stay marked unavailable instead of looking like
// a machine with no swap configured.
var collectSwapFunc = mem.SwapMemory

func collectMemoryWithOptions(includeSlowAnnotations bool) (MemoryStatus, error) {
	vm, err := mem.VirtualMemory()
	if err != nil {
		return MemoryStatus{}, err
	}

	swap, swapErr := collectSwapFunc()
	var swapAvailable *bool
	if swapErr != nil || swap == nil {
		unavailable := false
		swapAvailable = &unavailable
		swap = &mem.SwapMemoryStat{}
	} else {
		available := true
		swapAvailable = &available
	}
	var pressure string
	var sample *vmStatSample
	if includeSlowAnnotations {
		pressure = getMemoryPressure()
		// One slow-path vm_stat read feeds both the file-backed cache estimate
		// and the compressed footprint; readVMStatSample returns off-darwin.
		sample = readVMStatSample()
	}

	// On macOS, vm.Cached is 0, so the file-backed estimate comes from the
	// shared sample.
	cached := vm.Cached
	if sample != nil {
		cached = fileBackedFromSample(sample)
	}

	var compressedBytes *uint64
	compressionStatus := ""
	if includeSlowAnnotations {
		compressedBytes, compressionStatus = compressedFromSample(sample)
	}

	wired, appEstimate := memoryBreakdown(sample, vm.Total)
	return MemoryStatus{
		WiredBytes:        wired,
		AppEstimateBytes:  appEstimate,
		Used:              vm.Used,
		Total:             vm.Total,
		Available:         vm.Available,
		UsedPercent:       vm.UsedPercent,
		SwapUsed:          swap.Used,
		SwapTotal:         swap.Total,
		SwapAvailable:     swapAvailable,
		Cached:            cached,
		Pressure:          pressure,
		CompressedBytes:   compressedBytes,
		CompressionStatus: compressionStatus,
	}, nil
}

// getMemoryPressure reads the level the kernel publishes. The memory_pressure
// tool prints page counters and a free percentage but never names the level,
// so matching its output for "normal", "warn" or "critical" always came back
// empty (#1963).
func getMemoryPressure() string {
	if runtime.GOOS != "darwin" {
		return ""
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	out, err := runCmd(ctx, "/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level")
	if err != nil {
		return ""
	}
	return parseMemoryPressureLevel(out)
}

// parseMemoryPressureLevel maps kern.memorystatus_vm_pressure_level to the
// names status reports. The values are the DISPATCH_MEMORYPRESSURE_* levels:
// 1 normal, 2 warn, 4 critical. Anything else is unknown.
func parseMemoryPressureLevel(out string) string {
	switch strings.TrimSpace(out) {
	case "1":
		return "normal"
	case "2":
		return "warn"
	case "4":
		return "critical"
	}
	return ""
}
