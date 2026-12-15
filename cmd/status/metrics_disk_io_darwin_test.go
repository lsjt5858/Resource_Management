package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"os"
	"strings"
	"testing"
	"time"
	"unsafe"

	"github.com/ebitengine/purego"
	"github.com/shirou/gopsutil/v4/disk"
	"github.com/shirou/gopsutil/v4/host"
)

func diskIOFixture(name string, read, write uint64) map[string]disk.IOCountersStat {
	return map[string]disk.IOCountersStat{
		name: {Name: name, ReadBytes: read << 20, WriteBytes: write << 20},
	}
}

func diskIORegistryFixture(id, read, write uint64) map[uint64]diskIOCounter {
	return map[uint64]diskIOCounter{id: {readBytes: read << 20, writeBytes: write << 20}}
}

func TestDiskIOSampleAcceptsPresentZero(t *testing.T) {
	var sampler diskIOSampler
	start := time.Unix(100, 0)
	zero := diskIORegistryFixture(10, 0, 0)
	if s := sampler.observe(start, zero, nil); s.state != diskIOWarmup {
		t.Fatalf("present zero = state %v, want warmup", s.state)
	}
	next := start.Add(time.Second)
	if s := sampler.observe(next, zero, nil); s.state != diskIOReady || s.readRate != 0 || s.writeRate != 0 {
		t.Fatal("two present zero observations must establish an idle interval")
	}
}

func TestDiskIOSampleReusedBSDNameIsNewDevice(t *testing.T) {
	var c Collector
	start := time.Unix(100, 0)
	c.recordDiskIO(start, diskIOFixture("disk0", 1, 1), nil)
	c.diskIOSampler.observe(start, diskIORegistryFixture(10, 1, 1), nil)
	next := start.Add(time.Second)
	legacy := c.recordDiskIO(next, diskIOFixture("disk0", 4, 5), nil)
	replacement := diskIORegistryFixture(11, 4, 5)
	if s := c.diskIOSampler.observe(next, replacement, nil); s.state != diskIODevicesChanged || s.interval != 0 || s.readRate != 0 || s.writeRate != 0 {
		t.Fatalf("reused name = %+v, want devices changed without a rate", s)
	}
	if legacy.ReadRate != 3 || legacy.WriteRate != 4 {
		t.Fatalf("legacy rates = %v/%v, want the original aggregate delta", legacy.ReadRate, legacy.WriteRate)
	}
	if s := c.diskIOSampler.observe(next.Add(time.Second), diskIORegistryFixture(11, 6, 8), nil); s.state != diskIOReady || s.readRate != 2 || s.writeRate != 3 {
		t.Fatalf("replacement growth = %+v, want the delta from the new baseline", s)
	}
}

func TestDiskIOSampleUsesCounterTimeAndDistinguishesIdle(t *testing.T) {
	var c Collector
	start := time.Unix(100, 0)
	initial := diskIORegistryFixture(10, 30, 20)
	c.recordDiskIO(start, diskIOFixture("disk0", 30, 20), nil)
	if s := c.diskIOSampler.observe(start, initial, nil); s.state != diskIOWarmup || s.source != diskIOSourceIOKit {
		t.Fatalf("first sample = %+v, want warmup from IOKit", s)
	}
	idleAt := start.Add(250 * time.Millisecond)
	c.recordDiskIO(start.Add(time.Second), diskIOFixture("disk0", 30, 20), nil)
	if s := c.diskIOSampler.observe(idleAt, initial, nil); s.state != diskIOReady || !s.sampledAt.Equal(idleAt) || s.interval != 250*time.Millisecond || s.readRate != 0 || s.writeRate != 0 {
		t.Fatalf("idle sample = %+v, want verified zero rates over 250ms", s)
	}
	if s := c.diskIOSampler.observe(idleAt.Add(500*time.Millisecond), diskIORegistryFixture(10, 32, 23), nil); s.state != diskIOReady || s.interval != 500*time.Millisecond || s.readRate != 4 || s.writeRate != 6 {
		t.Fatalf("active sample = %+v, want 4/6 MiB/s over 500ms", s)
	}
	active := c.recordDiskIO(start.Add(2*time.Second), diskIOFixture("disk0", 32, 23), nil)
	if active.ReadRate != 2 || active.WriteRate != 3 {
		t.Fatalf("legacy rates = %v/%v, want 2/3 MiB/s over its original clock", active.ReadRate, active.WriteRate)
	}
}

func TestDiskIOSampleRebasesAfterDiscontinuity(t *testing.T) {
	start := time.Unix(100, 0)
	baseline := diskIORegistryFixture(10, 30, 20)
	baseline[11] = diskIOCounter{readBytes: 30 << 20, writeBytes: 10 << 20}
	added := diskIORegistryFixture(10, 31, 21)
	added[11] = baseline[11]
	added[12] = diskIOCounter{readBytes: 500 << 20, writeBytes: 200 << 20}
	reset := diskIORegistryFixture(10, 0, 20)
	reset[11] = diskIOCounter{readBytes: 90 << 20, writeBytes: 50 << 20}

	for _, tt := range []struct {
		name     string
		counters map[uint64]diskIOCounter
		state    diskIOSampleState
	}{
		{"added", added, diskIODevicesChanged},
		{"removed", diskIORegistryFixture(10, 31, 21), diskIODevicesChanged},
		{"reset to zero masked by another device", reset, diskIOCountersReset},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var sampler diskIOSampler
			sampler.observe(start, baseline, nil)
			second := start.Add(time.Second)
			if s := sampler.observe(second, tt.counters, nil); s.state != tt.state || s.interval != 0 || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("discontinuity = %+v, want state %v without a rate", s, tt.state)
			}
			third := second.Add(time.Second)
			if s := sampler.observe(third, tt.counters, nil); s.state != diskIOReady || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("sample after rebase = %+v, want verified zero rates", s)
			}
		})
	}
}

func TestDiskIOSampleRequiresTwoUsableObservationsAfterGap(t *testing.T) {
	start := time.Unix(100, 0)
	initial := diskIORegistryFixture(10, 12, 8)
	for _, tt := range []struct {
		name     string
		counters map[uint64]diskIOCounter
		err      error
		at       time.Time
		state    diskIOSampleState
	}{
		{"empty map", nil, nil, start.Add(time.Second), diskIOMissing},
		{"missing property", nil, errDarwinDiskIOStatsMissing, start.Add(time.Second), diskIOMissing},
		{"error even with counters", initial, errors.New("probe failed"), start.Add(time.Second), diskIOFailed},
		{"same observation time", initial, nil, start, diskIOInvalidInterval},
		{"backwards observation time", initial, nil, start.Add(-time.Second), diskIOInvalidInterval},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var sampler diskIOSampler
			sampler.observe(start, initial, nil)
			if s := sampler.observe(tt.at, tt.counters, tt.err); s.state != tt.state || s.interval != 0 {
				t.Fatalf("gap sample = %+v, want state %v without an interval", s, tt.state)
			}
			recoveryAt := start.Add(2 * time.Second)
			if s := sampler.observe(recoveryAt, diskIORegistryFixture(10, 18, 12), nil); s.state != diskIOWarmup {
				t.Fatalf("first sample after gap = %+v, want new baseline", s)
			}
			next := recoveryAt.Add(2 * time.Second)
			if s := sampler.observe(next, diskIORegistryFixture(10, 22, 18), nil); s.state != diskIOReady || s.readRate != 2 || s.writeRate != 3 {
				t.Fatalf("second sample after gap = %+v, want 2/3 MiB/s", s)
			}
		})
	}
}

func TestDiskIOSampleSurvivesSnapshotWithoutChangingJSON(t *testing.T) {
	c := Collector{rxHistoryBuf: NewRingBuffer(1), txHistoryBuf: NewRingBuffer(1)}
	start := time.Unix(100, 0)
	now := start.Add(2 * time.Second)
	c.recordDiskIO(start, diskIOFixture("disk0", 12, 8), nil)
	if gap := c.recordDiskIO(start.Add(time.Second), nil, errors.New("legacy probe failed")); gap.ReadRate != 0 || gap.WriteRate != 0 {
		t.Fatal("legacy rates must be zero on a probe failure")
	}
	c.diskIOSampler.observe(start, diskIORegistryFixture(10, 12, 8), nil)
	io := c.recordDiskIO(now, diskIOFixture("disk0", 18, 12), nil)
	io.sample = c.diskIOSampler.observe(start.Add(time.Second), diskIORegistryFixture(10, 18, 12), nil)
	snapshot := c.snapshotFromMetrics(now, &host.InfoStat{}, collectedMetrics{
		cpuStats: CPUStatus{LogicalCPU: 1}, diskIO: io,
	})
	if snapshot.DiskIO.sample.state != diskIOReady || snapshot.DiskIO.sample != io.sample {
		t.Fatal("snapshot lost the internal I/O sample")
	}
	var stdout, stderr bytes.Buffer
	if code := writeJSONSnapshot(&stdout, &stderr, snapshot, nil); code != 0 {
		t.Fatalf("one-shot encoder failed: %s", stderr.String())
	}
	var line bytes.Buffer
	if err := json.NewEncoder(&line).Encode(snapshot); err != nil {
		t.Fatal(err)
	}
	if strings.Count(line.String(), "\n") != 1 {
		t.Fatal("streaming encoder did not produce one line")
	}
	for _, data := range [][]byte{stdout.Bytes(), line.Bytes()} {
		var wire struct {
			DiskIO map[string]float64 `json:"disk_io"`
		}
		if err := json.Unmarshal(data, &wire); err != nil {
			t.Fatal(err)
		}
		if len(wire.DiskIO) != 2 || wire.DiskIO["read_rate"] != 3 || wire.DiskIO["write_rate"] != 2 {
			t.Fatalf("public disk_io = %v, want legacy fields only", wire.DiskIO)
		}
	}
}

func TestDiskIOSampleDecodesNativeCounterProperties(t *testing.T) {
	api, err := loadDarwinDiskIOAPI()
	if err != nil {
		t.Fatal(err)
	}
	lib, err := purego.Dlopen(darwinDiskIOCoreFoundation, purego.RTLD_LAZY|purego.RTLD_LOCAL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = purego.Dlclose(lib) })

	var createNumber func(uintptr, int, unsafe.Pointer) uintptr
	var createDictionary func(uintptr, int, uintptr, uintptr) uintptr
	var setValue func(uintptr, uintptr, uintptr)
	purego.RegisterLibFunc(&createNumber, lib, "CFNumberCreate")
	purego.RegisterLibFunc(&createDictionary, lib, "CFDictionaryCreateMutable")
	purego.RegisterLibFunc(&setValue, lib, "CFDictionarySetValue")

	own := func(t *testing.T, ref uintptr) uintptr {
		t.Helper()
		if ref == 0 {
			t.Fatal("could not create CoreFoundation fixture")
		}
		t.Cleanup(func() { api.cfRelease(ref) })
		return ref
	}
	zero, positive, negative := int64(0), int64(1<<50), int64(-1)
	fraction := 1.5
	zeroRef := own(t, createNumber(0, darwinDiskIOSInt64, unsafe.Pointer(&zero)))
	positiveRef := own(t, createNumber(0, darwinDiskIOSInt64, unsafe.Pointer(&positive)))
	negativeRef := own(t, createNumber(0, darwinDiskIOSInt64, unsafe.Pointer(&negative)))
	fractionRef := own(t, createNumber(0, 6 /* kCFNumberFloat64Type */, unsafe.Pointer(&fraction)))

	if _, err := api.decodeCounters(api.readKey); err == nil || errors.Is(err, errDarwinDiskIOStatsMissing) {
		t.Fatal("non-dictionary statistics must be rejected as malformed")
	}
	for _, tt := range []struct {
		name        string
		read, write uintptr
		state       diskIOSampleState
		want        diskIOCounter
	}{
		{name: "both zero", read: zeroRef, write: zeroRef, state: diskIOWarmup},
		{name: "zero next to a large counter", read: positiveRef, write: zeroRef, state: diskIOWarmup, want: diskIOCounter{readBytes: uint64(positive)}},
		{name: "absent read", write: zeroRef, state: diskIOMissing},
		{name: "absent write", read: zeroRef, state: diskIOMissing},
		{name: "not a number", read: api.readKey, write: zeroRef, state: diskIOFailed},
		{name: "negative", read: zeroRef, write: negativeRef, state: diskIOFailed},
		{name: "fractional", read: fractionRef, write: zeroRef, state: diskIOFailed},
	} {
		t.Run(tt.name, func(t *testing.T) {
			// Nil callbacks use pointer equality; the decoder uses these exact CFString keys.
			stats := own(t, createDictionary(0, 0, 0, 0))
			if tt.read != 0 {
				setValue(stats, api.readKey, tt.read)
			}
			if tt.write != 0 {
				setValue(stats, api.writeKey, tt.write)
			}
			got, err := api.decodeCounters(stats)
			var counters map[uint64]diskIOCounter
			if err == nil {
				counters = map[uint64]diskIOCounter{10: got}
			}
			var sampler diskIOSampler
			if s := sampler.observe(time.Unix(100, 0), counters, err); s.state != tt.state || got != tt.want {
				t.Fatalf("counter decoding = %+v, state %v, error %v; want %+v, state %v", got, s.state, err, tt.want, tt.state)
			}
		})
	}
}

type diskIOEnumerationDriver struct {
	id                    uint64
	readBytes, writeBytes int64
	noStatistics, noWrite bool
	writeConversionFails  bool
}

// Only the IOKit and CoreFoundation calls are faked. Each nonzero iterator,
// driver and Statistics reference handed to the enumerator must be released.
func enumerateDiskIOFixture(t *testing.T, invalid bool, drivers ...diskIOEnumerationDriver) (map[uint64]diskIOCounter, error) {
	t.Helper()
	const (
		iterator       = 100
		matching       = 1
		statisticsKey  = 2
		readKey        = 3
		writeKey       = 4
		dictionaryType = 1
		numberType     = 2
	)
	type number struct {
		bytes           int64
		conversionFails bool
	}
	objects := make(map[uint32]bool)
	properties := make(map[uintptr]map[uintptr]uintptr)
	numbers := make(map[uintptr]number)
	next := 0
	api := darwinDiskIOAPI{
		statisticsKey: statisticsKey, readKey: readKey, writeKey: writeKey,
		dictionaryType: dictionaryType, numberType: numberType,
		serviceMatching: func(class string) uintptr {
			if class != "IOBlockStorageDriver" {
				t.Fatalf("matched unexpected service class %q", class)
			}
			return matching
		},
		getServices: func(port uint32, query uintptr, out *uint32) int32 {
			if port != 0 || query != matching {
				t.Fatalf("getServices called with port %d and query %d", port, query)
			}
			*out = iterator
			objects[iterator] = true
			return 0
		},
		iteratorNext: func(handle uint32) uint32 {
			if handle != iterator || !objects[handle] {
				t.Fatalf("iterating with invalid handle %d", handle)
			}
			if next == len(drivers) {
				return 0
			}
			next++
			driver := uint32(next)
			objects[driver] = true
			return driver
		},
		iteratorValid: func(handle uint32) int32 {
			if handle != iterator || !objects[handle] || next != len(drivers) {
				t.Errorf("checking iterator %d before reaching the end", handle)
			}
			if invalid {
				return 0
			}
			return 1
		},
		registryID: func(driver uint32, out *uint64) int32 {
			*out = drivers[driver-1].id
			return 0
		},
		createProperty: func(driver uint32, key, _ uintptr, _ uint32) uintptr {
			d := drivers[driver-1]
			if key != statisticsKey || d.noStatistics {
				return 0
			}
			stats := 100 + uintptr(driver)*3
			read, write := stats+1, stats+2
			properties[stats] = map[uintptr]uintptr{readKey: read}
			numbers[read] = number{bytes: d.readBytes}
			if !d.noWrite {
				properties[stats][writeKey] = write
				numbers[write] = number{d.writeBytes, d.writeConversionFails}
			}
			return stats
		},
		objectRelease: func(handle uint32) int32 {
			if !objects[handle] {
				t.Errorf("released unowned IOKit handle %d", handle)
			}
			delete(objects, handle)
			return 0
		},
		cfRelease: func(ref uintptr) {
			if _, owned := properties[ref]; !owned {
				t.Errorf("released unowned CF reference %d", ref)
			}
			delete(properties, ref)
		},
		cfTypeID: func(ref uintptr) uint {
			if _, ok := properties[ref]; ok {
				return dictionaryType
			}
			if _, ok := numbers[ref]; ok {
				return numberType
			}
			return 0
		},
		cfDictValue:   func(dict, key uintptr) uintptr { return properties[dict][key] },
		cfNumberFloat: func(uintptr) bool { return false },
		cfNumberValue: func(ref uintptr, kind int, out *int64) bool {
			n, ok := numbers[ref]
			// A failed conversion can still write a value. The status must win.
			*out = n.bytes
			return ok && kind == darwinDiskIOSInt64 && !n.conversionFails
		},
	}
	counters, err := api.readCounters()
	if len(objects) != 0 || len(properties) != 0 {
		t.Errorf("unreleased IOKit handles: %v; unreleased Statistics references: %v", objects, properties)
	}
	return counters, err
}

func TestDarwinDiskIOEnumerationAcceptsMultipleDriversAndZero(t *testing.T) {
	first := diskIOEnumerationDriver{id: 41, readBytes: 4 << 20, writeBytes: 8 << 20}
	idle := diskIOEnumerationDriver{id: 42}
	want := map[uint64]diskIOCounter{41: {readBytes: 4 << 20, writeBytes: 8 << 20}, 42: {}}
	var sampler diskIOSampler
	start := time.Unix(100, 0)
	for i, state := range []diskIOSampleState{diskIOWarmup, diskIOReady} {
		counters, err := enumerateDiskIOFixture(t, false, first, idle)
		if err != nil || !maps.Equal(counters, want) {
			t.Fatalf("enumeration = %v, %v; want %v", counters, err, want)
		}
		at := start.Add(time.Duration(i) * time.Second)
		sample := sampler.observe(at, counters, err)
		if sample.state != state || sample.interval != time.Duration(i)*time.Second || sample.readRate != 0 || sample.writeRate != 0 {
			t.Fatalf("sample %d = %+v, want state %v and zero rates", i, sample, state)
		}
	}
}

func TestDarwinDiskIOEnumerationDiscardsIncompleteRound(t *testing.T) {
	first := diskIOEnumerationDriver{id: 41, readBytes: 4 << 20, writeBytes: 8 << 20}
	second := diskIOEnumerationDriver{id: 42, readBytes: 2 << 20, writeBytes: 3 << 20}
	for _, tt := range []struct {
		name, wantError string
		drivers         []diskIOEnumerationDriver
		invalid         bool
		state           diskIOSampleState
	}{
		{
			name: "second driver has no Statistics", wantError: "Statistics property:",
			drivers: []diskIOEnumerationDriver{first, {id: second.id, noStatistics: true}},
			state:   diskIOMissing,
		},
		{
			name: "second driver has no write counter", wantError: "Bytes (Write):",
			drivers: []diskIOEnumerationDriver{first, {id: second.id, readBytes: second.readBytes, noWrite: true}},
			state:   diskIOMissing,
		},
		{
			name: "second driver write conversion fails", wantError: "outside the nonnegative signed 64-bit range",
			drivers: []diskIOEnumerationDriver{first, {id: second.id, readBytes: second.readBytes, writeBytes: second.writeBytes, writeConversionFails: true}},
			state:   diskIOFailed,
		},
		{
			name: "second driver repeats registry ID", wantError: "duplicate disk driver registry ID",
			drivers: []diskIOEnumerationDriver{first, {id: first.id, readBytes: second.readBytes, writeBytes: second.writeBytes}},
			state:   diskIOFailed,
		},
		{
			name: "iterator invalid after first driver", wantError: "iterator was invalidated",
			drivers: []diskIOEnumerationDriver{first}, invalid: true,
			state: diskIOFailed,
		},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var sampler diskIOSampler
			start := time.Unix(100, 0)
			observe := func(at time.Time, a, b diskIOEnumerationDriver) diskIOSample {
				t.Helper()
				counters, err := enumerateDiskIOFixture(t, false, a, b)
				if err != nil {
					t.Fatalf("complete enumeration failed: %v", err)
				}
				return sampler.observe(at, counters, err)
			}
			if s := observe(start, first, second); s.state != diskIOWarmup {
				t.Fatalf("baseline = %+v, want warmup", s)
			}

			counters, err := enumerateDiskIOFixture(t, tt.invalid, tt.drivers...)
			if counters != nil || err == nil || !strings.Contains(err.Error(), tt.wantError) {
				t.Fatalf("incomplete enumeration = %v, %v; want nil counters and %q", counters, err, tt.wantError)
			}
			if s := sampler.observe(start.Add(time.Second), counters, err); s.state != tt.state || s.interval != 0 || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("incomplete sample = %+v, want state %v without a rate", s, tt.state)
			}
			if s := observe(start.Add(2*time.Second), first, second); s.state != diskIOWarmup || s.interval != 0 || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("first complete sample after gap = %+v, want warmup without a rate", s)
			}
			nextFirst, nextSecond := first, second
			nextFirst.readBytes += 1 << 20
			nextFirst.writeBytes += 2 << 20
			nextSecond.readBytes += 2 << 20
			nextSecond.writeBytes += 3 << 20
			if s := observe(start.Add(3*time.Second), nextFirst, nextSecond); s.state != diskIOReady || s.interval != time.Second || s.readRate != 3 || s.writeRate != 5 {
				t.Fatalf("second complete sample after gap = %+v, want 3/5 MiB/s over one second", s)
			}
		})
	}
}

func TestDiskIOSampleNativeSmoke(t *testing.T) {
	if os.Getenv("MOLE_TEST_LIVE_DISK_IO") != "1" {
		t.Skip("set MOLE_TEST_LIVE_DISK_IO=1 to sample the local macOS storage drivers")
	}
	var c Collector
	for _, want := range []diskIOSampleState{diskIOWarmup, diskIOReady} {
		got := c.collectDiskIO(time.Now()).sample
		if got.source != diskIOSourceIOKit || got.state != want {
			_, err := readDarwinDiskIOCounters()
			t.Fatalf("native disk I/O state = %v, want %v (diagnostic read: %v)", got.state, want, err)
		}
	}
}

// TestDiskIOSampleNativeOwnFileWorkload drives a paired interval with a file
// owned by the test in the system temp dir (outside the repo, internal disk
// only). It does not scan user content, touch an external volume, or attach a
// peripheral. Positive read/write deltas are logged, not asserted: APFS cache
// and driver attribution can leave one direction at zero over a short window.
// Opt-in behind the same live gate as the native smoke test.
func TestDiskIOSampleNativeOwnFileWorkload(t *testing.T) {
	if os.Getenv("MOLE_TEST_LIVE_DISK_IO") != "1" {
		t.Skip("set MOLE_TEST_LIVE_DISK_IO=1 to sample the local macOS storage drivers")
	}
	dir := t.TempDir()
	if strings.HasPrefix(dir, "/Volumes/") {
		t.Skip("fixture directory is on an external volume; external-disk evidence stays behind its own gate")
	}

	var c Collector
	baseline := c.collectDiskIO(time.Now()).sample
	if baseline.state != diskIOWarmup {
		t.Fatalf("baseline state = %v, want warmup", baseline.state)
	}

	path := dir + "/mole-disk-fixture.bin"
	chunk := make([]byte, 1<<20)
	writer, err := os.Create(path)
	if err != nil {
		t.Fatalf("create fixture: %v", err)
	}
	for i := 0; i < 16; i++ {
		if _, err := writer.Write(chunk); err != nil {
			t.Fatalf("write fixture: %v", err)
		}
	}
	if err := writer.Sync(); err != nil {
		t.Fatalf("sync fixture: %v", err)
	}
	_ = writer.Close()
	for pass := 0; pass < 2; pass++ {
		reader, err := os.Open(path)
		if err != nil {
			t.Fatalf("open fixture pass %d: %v", pass, err)
		}
		if _, err := io.Copy(io.Discard, reader); err != nil {
			t.Fatalf("read fixture pass %d: %v", pass, err)
		}
		_ = reader.Close()
	}

	second := c.collectDiskIO(time.Now()).sample
	if second.source != diskIOSourceIOKit || second.state != diskIOReady {
		t.Fatalf("post-workload state = %+v, want ready IOKit sample", second)
	}
	t.Logf("own-file workload interval: read %.3f MiB/s, write %.3f MiB/s", second.readRate, second.writeRate)
}
