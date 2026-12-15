package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const (
	systemProfilerTimeout = 4 * time.Second
	macGPUInfoTTL         = 10 * time.Minute
	macGPUUsageTTL        = 5 * time.Second
	powermetricsTimeout   = 2 * time.Second
)

// Regex for GPU usage parsing.
var (
	gpuActiveResidencyRe = regexp.MustCompile(`GPU HW active residency:\s+([\d.]+)%`)
	gpuIdleResidencyRe   = regexp.MustCompile(`GPU idle residency:\s+([\d.]+)%`)
)

func (c *Collector) collectGPU(now time.Time) ([]GPUStatus, error) {
	if runtime.GOOS == "darwin" {
		// Static GPU info (cached 10 min).
		if len(c.cachedGPU) == 0 || c.lastGPUAt.IsZero() || now.Sub(c.lastGPUAt) >= macGPUInfoTTL {
			if gpus, err := readMacGPUInfo(); err == nil && len(gpus) > 0 {
				c.cachedGPU = gpus
				c.lastGPUAt = now
			}
		}

		// Real-time GPU usage.
		if len(c.cachedGPU) > 0 {
			usage := c.getMacGPUUsage(now)
			result := make([]GPUStatus, len(c.cachedGPU))
			copy(result, c.cachedGPU)
			// Apply the root-only powermetrics residency to the first GPU, the
			// original semantics: non-root leaves Usage at -1.
			if len(result) > 0 {
				result[0].Usage = usage
			}
			// Unprivileged IOAccelerator backfill. There is no trusted device
			// identity tying a system_profiler row to an IORegistry dictionary,
			// so an index pair is only safe when there is exactly one identified
			// GPU and exactly one registry dictionary. Multi-card setups are
			// left to the static info instead of guessing mappings or
			// broadcasting one residency to every card. Renderer/Tiler stages
			// are not summed into Device, and allocated memory is never
			// promoted to VRAM total.
			ioStats := readIOAcceleratorGPUStats()
			if len(result) == 1 && len(ioStats) == 1 {
				stats := ioStats[0]
				if usage < 0 && stats.deviceUtilizationOK {
					result[0].Usage = stats.deviceUtilizationPct
				}
				if stats.inUseMemoryOK {
					result[0].MemoryUsed = float64(stats.inUseMemoryBytes) / 1024 / 1024
				}
			}
			return result, nil
		}
	}

	ctx, cancel := context.WithTimeout(context.Background(), 600*time.Millisecond)
	defer cancel()

	if !commandExists("nvidia-smi") {
		return []GPUStatus{{
			Name: "No GPU metrics available",
			Note: "Install nvidia-smi or use platform-specific metrics",
		}}, nil
	}

	out, err := runCmd(ctx, "nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total,name", "--format=csv,noheader,nounits")
	if err != nil {
		return nil, err
	}

	var gpus []GPUStatus
	for line := range strings.Lines(strings.TrimSpace(out)) {
		fields := strings.Split(line, ",")
		if len(fields) < 4 {
			continue
		}
		util, _ := strconv.ParseFloat(strings.TrimSpace(fields[0]), 64)
		memUsed, _ := strconv.ParseFloat(strings.TrimSpace(fields[1]), 64)
		memTotal, _ := strconv.ParseFloat(strings.TrimSpace(fields[2]), 64)
		name := strings.TrimSpace(fields[3])

		gpus = append(gpus, GPUStatus{
			Name:        name,
			Usage:       util,
			MemoryUsed:  memUsed,
			MemoryTotal: memTotal,
		})
	}

	if len(gpus) == 0 {
		return []GPUStatus{{
			Name: "GPU read failed",
			Note: "Verify nvidia-smi availability",
		}}, nil
	}

	return gpus, nil
}

func readMacGPUInfo() ([]GPUStatus, error) {
	ctx, cancel := context.WithTimeout(context.Background(), systemProfilerTimeout)
	defer cancel()

	if !commandExists("system_profiler") {
		return nil, errors.New("system_profiler unavailable")
	}

	out, err := runCmd(ctx, "system_profiler", "-json", "SPDisplaysDataType")
	if err != nil {
		return nil, err
	}

	var data struct {
		Displays []struct {
			Name   string `json:"_name"`
			VRAM   string `json:"spdisplays_vram"`
			Vendor string `json:"spdisplays_vendor"`
			Metal  string `json:"spdisplays_metal"`
			Cores  string `json:"sppci_cores"`
		} `json:"SPDisplaysDataType"`
	}
	if err := json.Unmarshal([]byte(out), &data); err != nil {
		return nil, err
	}

	var gpus []GPUStatus
	for _, d := range data.Displays {
		if d.Name == "" {
			continue
		}
		noteParts := []string{}
		if d.VRAM != "" {
			noteParts = append(noteParts, "VRAM "+d.VRAM)
		}
		if d.Metal != "" {
			noteParts = append(noteParts, d.Metal)
		}
		if d.Vendor != "" {
			noteParts = append(noteParts, d.Vendor)
		}
		note := strings.Join(noteParts, " · ")
		coreCount, _ := strconv.Atoi(d.Cores)
		gpus = append(gpus, GPUStatus{
			Name:      d.Name,
			Usage:     -1, // Will be updated with real-time data
			CoreCount: coreCount,
			Note:      note,
		})
	}

	if len(gpus) == 0 {
		return []GPUStatus{{
			Name: "GPU info unavailable",
			Note: "Unable to parse system_profiler output",
		}}, nil
	}

	return gpus, nil
}

func (c *Collector) getMacGPUUsage(now time.Time) float64 {
	if !c.lastGPUUsageAt.IsZero() && now.Sub(c.lastGPUUsageAt) < macGPUUsageTTL {
		return c.cachedGPUUsage
	}

	usage := getMacGPUUsage()
	c.cachedGPUUsage = usage
	c.lastGPUUsageAt = now
	return usage
}

// ioAcceleratorGPUStats is the unprivileged IOAccelerator evidence parsed
// from ioreg. Device utilization and in-use system memory feed the existing
// GPU JSON usage/memory_used fields; Renderer/Tiler stages and allocated
// memory stay internal and are never published. Renderer and Tiler
// utilization are separate pipeline stages and must never be added to Device.
type ioAcceleratorGPUStats struct {
	deviceUtilizationPct   float64
	deviceUtilizationOK    bool
	rendererUtilizationPct float64
	rendererUtilizationOK  bool
	tilerUtilizationPct    float64
	tilerUtilizationOK     bool
	inUseMemoryBytes       uint64
	inUseMemoryOK          bool
	allocatedMemoryBytes   uint64
	allocatedMemoryOK      bool
}

// readIOAcceleratorGPUStats reads the unprivileged IOAccelerator registry
// statistics. A missing tool, error, or unparsable entry leaves the readings
// unverified (OK flag false) rather than a zero fallback.
func readIOAcceleratorGPUStats() []ioAcceleratorGPUStats {
	if runtime.GOOS != "darwin" || !commandExists("ioreg") {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	out, err := runCmd(ctx, "ioreg", "-r", "-c", "IOAccelerator", "-l")
	if err != nil {
		return nil
	}
	return parseIOAcceleratorGPUStats(out)
}

var ioStatsNumberRe = regexp.MustCompile(`"([^"]+)"=([0-9]+(?:\.[0-9]+)?)`)

// parseIOAcceleratorGPUStats extracts every PerformanceStatistics dictionary
// from ioreg -r -c IOAccelerator -l output. A missing or non-numeric reading
// stays its OK flag false; it is not coerced to 0.
func parseIOAcceleratorGPUStats(out string) []ioAcceleratorGPUStats {
	const marker = `"PerformanceStatistics" = {`
	var stats []ioAcceleratorGPUStats
	rest := out
	for {
		idx := strings.Index(rest, marker)
		if idx < 0 {
			break
		}
		body, after := braceBodyAfter(rest[idx+len(marker):])
		stats = append(stats, parseStatsDictionary(body))
		rest = after
	}
	return stats
}

func braceBodyAfter(afterOpen string) (body, remainder string) {
	depth := 1
	for i := 0; i < len(afterOpen); i++ {
		switch afterOpen[i] {
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				return afterOpen[:i], afterOpen[i+1:]
			}
		}
	}
	return afterOpen, ""
}

func parseStatsDictionary(body string) ioAcceleratorGPUStats {
	var stats ioAcceleratorGPUStats
	for _, match := range ioStatsNumberRe.FindAllStringSubmatch(body, -1) {
		key, raw := match[1], match[2]
		value, err := strconv.ParseFloat(raw, 64)
		if err != nil {
			continue
		}
		switch key {
		case "Device Utilization %":
			stats.deviceUtilizationPct, stats.deviceUtilizationOK = clampedPct(value)
		case "Renderer Utilization %":
			stats.rendererUtilizationPct, stats.rendererUtilizationOK = clampedPct(value)
		case "Tiler Utilization %":
			stats.tilerUtilizationPct, stats.tilerUtilizationOK = clampedPct(value)
		case "In use system memory":
			stats.inUseMemoryBytes, stats.inUseMemoryOK = uint64Reading(match[2])
		case "Alloc system memory":
			stats.allocatedMemoryBytes, stats.allocatedMemoryOK = uint64Reading(match[2])
		}
	}
	return stats
}

func clampedPct(value float64) (float64, bool) {
	if value < 0 || value > 100 {
		return 0, false
	}
	return value, true
}

// uint64Reading parses a whole non-negative integer token. Fractional bytes,
// signed values, junk suffixes and uint64 overflow are rejected instead of
// being truncated or wrapped through a float conversion.
func uint64Reading(raw string) (uint64, bool) {
	value, err := strconv.ParseUint(raw, 10, 64)
	if err != nil {
		return 0, false
	}
	return value, true
}

// getMacGPUUsage reads GPU active residency from powermetrics.
func getMacGPUUsage() float64 {
	// powermetrics requires root privileges; avoid spawning a doomed subprocess.
	if os.Geteuid() != 0 {
		return -1
	}
	ctx, cancel := context.WithTimeout(context.Background(), powermetricsTimeout)
	defer cancel()

	// powermetrics may require root.
	out, err := runCmd(ctx, "powermetrics", "--samplers", "gpu_power", "-i", "500", "-n", "1")
	if err != nil {
		return -1
	}

	// Parse "GPU HW active residency: X.XX%".
	matches := gpuActiveResidencyRe.FindStringSubmatch(out)
	if len(matches) >= 2 {
		usage, err := strconv.ParseFloat(matches[1], 64)
		if err == nil {
			return usage
		}
	}

	// Fallback: parse idle residency and derive active.
	matchesIdle := gpuIdleResidencyRe.FindStringSubmatch(out)
	if len(matchesIdle) >= 2 {
		idle, err := strconv.ParseFloat(matchesIdle[1], 64)
		if err == nil {
			return 100.0 - idle
		}
	}

	return -1
}
