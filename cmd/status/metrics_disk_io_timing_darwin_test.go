package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"math"
	"os"
	"os/exec"
	"slices"
	"syscall"
	"testing"
	"time"

	"github.com/shirou/gopsutil/v4/disk"
	"golang.org/x/sys/unix"
)

func enableDiskIOTiming(t *testing.T) {
	t.Helper()
	if os.Getenv("MOLE_TEST_DISK_IO_TIMING") != "1" {
		t.Skip("set MOLE_TEST_DISK_IO_TIMING=1 for short live disk I/O timing")
	}
	t.Setenv("HOME", t.TempDir())
	t.Setenv("MOLE_TEST_NO_AUTH", "1")
}

// Run this test alone, once per process, to keep the bindings cold.
func TestDiskIOColdTiming(t *testing.T) {
	enableDiskIOTiming(t)

	start := time.Now()
	legacy, err := disk.IOCounters()
	legacyElapsed := time.Since(start)
	if err != nil || len(legacy) == 0 {
		t.Fatal("legacy disk I/O probe did not produce usable counters")
	}
	start = time.Now()
	_, err = loadDarwinDiskIOAPI()
	bindElapsed := time.Since(start)
	if err != nil {
		t.Fatal("could not bind native disk I/O probe")
	}
	start = time.Now()
	native, err := readDarwinDiskIOCounters()
	readElapsed := time.Since(start)
	if err != nil || len(native) == 0 {
		t.Fatal("native disk I/O probe did not produce usable counters")
	}
	t.Logf("cold: gopsutil=%.2fµs bind=%.2fµs enumerate=%.2fµs",
		diskIOMicros(legacyElapsed), diskIOMicros(bindElapsed), diskIOMicros(readElapsed))
}

func TestDiskIOPairedTiming(t *testing.T) {
	enableDiskIOTiming(t)

	var legacy, current, native Collector
	legacyRead := func() time.Duration {
		at := time.Now()
		counters, err := disk.IOCounters()
		legacy.recordDiskIO(at, counters, err)
		elapsed := time.Since(at)
		if !legacy.lastDiskAt.Equal(at) {
			t.Fatal("legacy disk I/O probe did not produce usable counters")
		}
		return elapsed
	}
	currentRead := func() time.Duration {
		at := time.Now()
		result := current.collectDiskIO(at)
		elapsed := time.Since(at)
		if !current.lastDiskAt.Equal(at) || result.sample.state != diskIOReady {
			t.Fatal("combined disk I/O probe did not produce usable counters from both sources")
		}
		return elapsed
	}
	nativeRead := func() time.Duration {
		at := time.Now()
		result := native.collectDiskIOSample()
		elapsed := time.Since(at)
		if result.state != diskIOReady {
			t.Fatal("native disk I/O probe did not produce usable counters")
		}
		return elapsed
	}

	// Initialize both framework bindings and all three collector baselines.
	_ = legacyRead()
	current.collectDiskIO(time.Now())
	native.collectDiskIOSample()
	for range 3 {
		_ = legacyRead()
		_ = currentRead()
		_ = nativeRead()
	}

	reportDiskIOTimingPairs(t, 128, legacyRead, currentRead)
	nativeTimes := make([]time.Duration, 128)
	for i := range nativeTimes {
		nativeTimes[i] = nativeRead()
	}
	reportDiskIOTiming(t, "IOKit only", nativeTimes)
}

// Build both commands from ed822bb. Use a Go overlay to restore only the
// parent revision's DiskIO implementation in the legacy binary.
func TestDiskIOLegacyOutputTiming(t *testing.T) {
	enableDiskIOTiming(t)
	legacy := os.Getenv("MOLE_TEST_DISK_IO_LEGACY_BIN")
	current := os.Getenv("MOLE_TEST_DISK_IO_CURRENT_BIN")
	if legacy == "" || current == "" {
		t.Skip("set both MOLE_TEST_DISK_IO_LEGACY_BIN and MOLE_TEST_DISK_IO_CURRENT_BIN")
	}
	if legacy == current {
		t.Fatal("legacy and current binary paths must differ")
	}

	for _, workload := range []struct {
		flag  string
		pairs int
		limit time.Duration
	}{
		{"--watch", 24, 3 * time.Second},
		// Full collection includes subprocess probes with multi-second
		// deadlines. Keep this run short by taking fewer pairs.
		{"--json", 6, 8 * time.Second},
	} {
		flag := workload.flag
		t.Run(flag, func(t *testing.T) {
			measure := func(bin string) func() time.Duration {
				return func() time.Duration {
					ctx, cancel := context.WithTimeout(context.Background(), workload.limit)
					defer cancel()
					cmd := exec.CommandContext(ctx, bin, flag)
					cmd.Stderr = io.Discard
					// Bound our own collector and any subprocesses it started.
					cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
					cmd.Cancel = func() error {
						err := unix.Kill(-cmd.Process.Pid, unix.SIGKILL)
						if err == unix.ESRCH {
							return os.ErrProcessDone
						}
						return err
					}
					start := time.Now()
					if flag == "--json" {
						data, err := cmd.Output()
						elapsed := time.Since(start)
						if err != nil || !json.Valid(data) {
							if ctx.Err() != nil {
								t.Fatal("status JSON snapshot exceeded the probe deadline")
							}
							t.Fatal("status did not complete a JSON snapshot")
						}
						return elapsed
					}

					stdout, err := cmd.StdoutPipe()
					if err != nil || cmd.Start() != nil {
						t.Fatal("could not start status output probe")
					}
					line, err := bufio.NewReader(stdout).ReadBytes('\n')
					elapsed := time.Since(start)
					// Watch exits on a closed pipe. It may already be starting
					// full collection, so allow only a short exit grace period.
					_ = stdout.Close()
					stop := time.AfterFunc(25*time.Millisecond, cancel)
					_ = cmd.Wait()
					stop.Stop()
					if err != nil || !json.Valid(line) {
						t.Fatal("status did not emit a first NDJSON snapshot")
					}
					return elapsed
				}
			}
			a, b := measure(legacy), measure(current)
			if flag == "--watch" {
				// Prime executable and kernel caches; every timed child
				// still starts with a fresh collector and framework bindings.
				_, _ = a(), b()
			}
			reportDiskIOTimingPairs(t, workload.pairs, a, b)
		})
	}
}

func reportDiskIOTimingPairs(t *testing.T, n int, legacy, current func() time.Duration) {
	t.Helper()
	a, b, delta := make([]time.Duration, n), make([]time.Duration, n), make([]time.Duration, n)
	for i := range n {
		// Balance whether each path runs before or after its counterpart.
		if i%2 == 0 {
			a[i], b[i] = legacy(), current()
		} else {
			b[i], a[i] = current(), legacy()
		}
		delta[i] = b[i] - a[i]
	}
	reportDiskIOTiming(t, "gopsutil", a)
	reportDiskIOTiming(t, "gopsutil+IOKit", b)
	reportDiskIOTiming(t, "paired delta", delta)
}

func reportDiskIOTiming(t *testing.T, label string, values []time.Duration) {
	t.Helper()
	slices.Sort(values)
	n := float64(len(values))
	var mean, variance float64
	for _, v := range values {
		mean += diskIOMicros(v) / n
	}
	for _, v := range values {
		diff := diskIOMicros(v) - mean
		variance += diff * diff / (n - 1)
	}
	median := (diskIOMicros(values[(len(values)-1)/2]) + diskIOMicros(values[len(values)/2])) / 2
	t.Logf("%s n=%d mean=%.2fµs median=%.2fµs p95=%.2fµs SD=%.2fµs variance=%.2fµs²",
		label, len(values), mean, median, diskIOMicros(values[int(math.Ceil(0.95*n))-1]), math.Sqrt(variance), variance)
}

func diskIOMicros(d time.Duration) float64 {
	return float64(d) / float64(time.Microsecond)
}
