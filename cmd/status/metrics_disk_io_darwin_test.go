package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/shirou/gopsutil/v4/disk"
	"github.com/shirou/gopsutil/v4/host"
)

func diskIOFixture(name string, read, write uint64) map[string]disk.IOCountersStat {
	return map[string]disk.IOCountersStat{
		name: {Name: name, ReadBytes: read << 20, WriteBytes: write << 20},
	}
}

func TestDiskIOSampleUsesCounterTimeAndDistinguishesIdle(t *testing.T) {
	var c Collector
	start := time.Unix(100, 0)
	initial := diskIOFixture("disk0", 30, 20)
	first := c.recordDiskIO(start, start, initial, nil)
	if first.sample.state != diskIOWarmup || first.sample.source != diskIOSourceGopsutil {
		t.Fatalf("first sample = %+v, want warmup from gopsutil", first.sample)
	}
	idleAt := start.Add(250 * time.Millisecond)
	idle := c.recordDiskIO(start.Add(time.Second), idleAt, initial, nil)
	if s := idle.sample; s.state != diskIOReady || !s.sampledAt.Equal(idleAt) || s.interval != 250*time.Millisecond || s.readRate != 0 || s.writeRate != 0 {
		t.Fatalf("idle sample = %+v, want verified zero rates over 250ms", s)
	}
	active := c.recordDiskIO(start.Add(2*time.Second), idleAt.Add(500*time.Millisecond), diskIOFixture("disk0", 32, 23), nil)
	if s := active.sample; s.state != diskIOReady || s.interval != 500*time.Millisecond || s.readRate != 4 || s.writeRate != 6 {
		t.Fatalf("active sample = %+v, want 4/6 MiB/s over 500ms", s)
	}
	if active.ReadRate != 2 || active.WriteRate != 3 {
		t.Fatalf("legacy rates = %v/%v, want 2/3 MiB/s over its original clock", active.ReadRate, active.WriteRate)
	}
}

func TestDiskIOSampleRebasesAfterDiscontinuity(t *testing.T) {
	start := time.Unix(100, 0)
	baseline := diskIOFixture("disk0", 30, 20)
	baseline["disk1"] = disk.IOCountersStat{Name: "disk1", ReadBytes: 30 << 20, WriteBytes: 10 << 20}
	added := diskIOFixture("disk0", 31, 21)
	added["disk1"] = baseline["disk1"]
	added["disk2"] = disk.IOCountersStat{Name: "disk2", ReadBytes: 500 << 20, WriteBytes: 200 << 20}
	replaced := diskIOFixture("disk0", 31, 21)
	replaced["disk2"] = added["disk2"]
	reset := diskIOFixture("disk0", 3, 2)
	reset["disk1"] = disk.IOCountersStat{Name: "disk1", ReadBytes: 90 << 20, WriteBytes: 50 << 20}

	for _, tt := range []struct {
		name     string
		counters map[string]disk.IOCountersStat
		state    diskIOSampleState
	}{
		{"added", added, diskIODevicesChanged},
		{"removed", diskIOFixture("disk0", 31, 21), diskIODevicesChanged},
		{"replaced", replaced, diskIODevicesChanged},
		{"reset masked by another device", reset, diskIOCountersReset},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var c Collector
			c.recordDiskIO(start, start, baseline, nil)
			second := start.Add(time.Second)
			change := c.recordDiskIO(second, second, tt.counters, nil)
			if s := change.sample; s.state != tt.state || s.interval != 0 || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("discontinuity = %+v, want state %v without a rate", s, tt.state)
			}
			if tt.state == diskIOCountersReset && (change.ReadRate != 33 || change.WriteRate != 22) {
				t.Fatalf("legacy aggregate changed: got %v/%v, want 33/22", change.ReadRate, change.WriteRate)
			}
			third := second.Add(time.Second)
			if s := c.recordDiskIO(third, third, tt.counters, nil).sample; s.state != diskIOReady || s.readRate != 0 || s.writeRate != 0 {
				t.Fatalf("sample after rebase = %+v, want verified zero rates", s)
			}
		})
	}
}

func TestDiskIOSampleRequiresTwoUsableObservationsAfterGap(t *testing.T) {
	start := time.Unix(100, 0)
	initial := diskIOFixture("disk0", 12, 8)
	for _, tt := range []struct {
		name     string
		counters map[string]disk.IOCountersStat
		err      error
		at       time.Time
		state    diskIOSampleState
	}{
		{"empty map", nil, nil, start.Add(time.Second), diskIOMissing},
		{"error even with counters", initial, errors.New("probe failed"), start.Add(time.Second), diskIOFailed},
		{"zero cumulative counter lacks evidence", diskIOFixture("disk0", 12, 0), nil, start.Add(time.Second), diskIOMissing},
		{"empty device identity", diskIOFixture("", 12, 8), nil, start.Add(time.Second), diskIOMissing},
		{"same observation time", initial, nil, start, diskIOInvalidInterval},
		{"backwards observation time", initial, nil, start.Add(-time.Second), diskIOInvalidInterval},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var c Collector
			c.recordDiskIO(start, start, initial, nil)
			gap := c.recordDiskIO(start.Add(time.Second), tt.at, tt.counters, tt.err)
			if s := gap.sample; s.state != tt.state || s.interval != 0 {
				t.Fatalf("gap sample = %+v, want state %v without an interval", s, tt.state)
			}
			recoveryAt := start.Add(2 * time.Second)
			recovery := c.recordDiskIO(recoveryAt, recoveryAt, diskIOFixture("disk0", 18, 12), nil)
			if recovery.sample.state != diskIOWarmup {
				t.Fatalf("first sample after gap = %+v, want new baseline", recovery.sample)
			}
			if tt.err != nil || len(tt.counters) == 0 {
				if gap.ReadRate != 0 || gap.WriteRate != 0 || recovery.ReadRate != 3 || recovery.WriteRate != 2 {
					t.Fatal("legacy rates must still bridge a failed or empty observation")
				}
			}
			next := recoveryAt.Add(2 * time.Second)
			if s := c.recordDiskIO(next, next, diskIOFixture("disk0", 22, 18), nil).sample; s.state != diskIOReady || s.readRate != 2 || s.writeRate != 3 {
				t.Fatalf("second sample after gap = %+v, want 2/3 MiB/s", s)
			}
		})
	}
}

func TestDiskIOSampleSurvivesSnapshotWithoutChangingJSON(t *testing.T) {
	c := Collector{rxHistoryBuf: NewRingBuffer(1), txHistoryBuf: NewRingBuffer(1)}
	start := time.Unix(100, 0)
	now := start.Add(2 * time.Second)
	c.recordDiskIO(start, start, diskIOFixture("disk0", 12, 8), nil)
	io := c.recordDiskIO(now, start.Add(time.Second), diskIOFixture("disk0", 18, 12), nil)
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
