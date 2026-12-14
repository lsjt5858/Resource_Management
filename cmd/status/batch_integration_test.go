package main

// Subprocess-level integration for the F100/F101/F102 batch. The helper runs the
// real production entrypoint (runWatchStdout / Collect + JSON encode) with
// deterministic fixtures bound only at the collector seam; the outer test
// drives that helper as a child process and decodes the real stdout stream.
// No flag default, UI binding, or production collector behavior is changed here.

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	gopsutildisk "github.com/shirou/gopsutil/v4/disk"
	gopsutilnet "github.com/shirou/gopsutil/v4/net"
)

// batchInstallCommonStubs neuters optional external probes so the helper child
// stays hermetic: route/proc branching is left to each scenario fixture.
func batchInstallCommonStubs(routeOut string, netCounters func(bool) ([]gopsutilnet.IOCountersStat, error), procs func() (processSample, error)) {
	commandExists = func(string) bool { return false }
	runCmd = func(_ context.Context, name string, _ ...string) (string, error) {
		if name == "route" {
			return routeOut, nil
		}
		return "", errors.New("optional metric unavailable")
	}
	diskPartitionsFunc = func(bool) ([]gopsutildisk.PartitionStat, error) {
		return []gopsutildisk.PartitionStat{{Device: "/dev/disk3s1", Mountpoint: "/", Fstype: "apfs"}}, nil
	}
	diskUsageFunc = func(string) (*gopsutildisk.UsageStat, error) {
		return &gopsutildisk.UsageStat{Total: 2 << 30, Used: 1 << 30, Free: 1 << 30, UsedPercent: 50}, nil
	}
	collectCPUFunc = func() (CPUStatus, error) { return CPUStatus{LogicalCPU: 2}, nil }
	collectMemoryFunc = func() (MemoryStatus, error) { return MemoryStatus{Total: 8 << 30}, nil }
	if netCounters != nil {
		ioCountersFunc = netCounters
	}
	if procs != nil {
		collectProcessesFunc = procs
	}
}

// ---- F100: controlled process stream through the production watch stream ----

func TestBatchF100WatchHelper(t *testing.T) {
	if os.Getenv("MOLE_BATCH_F100") == "" {
		t.Skip("f100 watch subprocess helper")
	}
	var calls atomic.Int32
	procs := func() (processSample, error) {
		n := calls.Add(1)
		var cpu float64
		switch {
		case n == 1:
			cpu = 10 // below threshold
		case n == 2, n == 3:
			cpu = 80 // above, sample 2 first crosses; sample 3 outlasts the window
		default:
			cpu = 10 // drops back, alert resets
		}
		return processSample{parentsAvailable: true, processes: []ProcessInfo{
			{PID: 4321, PPID: 1, State: "S", Name: "fixture", CPU: cpu},
		}}, nil
	}
	batchInstallCommonStubs("", nil, procs)

	// Short explicit window passed through the production flag globals; the
	// default 5m is untouched for real invocations.
	*procCPUAlerts = true
	*procCPUThreshold = 50
	*procCPUWindow = 40 * time.Millisecond
	runWatchStdout(time.Second)
}

func TestBatchF100WatchAlertThroughProductionStream(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestBatchF100WatchHelper$")
	cmd.Env = append(os.Environ(), "MOLE_BATCH_F100=1", "HOME="+t.TempDir(), "MOLE_TEST_NO_AUTH=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()

	var records []MetricsSnapshot
	decoder := json.NewDecoder(stdout)
	for len(records) < 6 {
		var s MetricsSnapshot
		if err := decoder.Decode(&s); err != nil {
			break
		}
		records = append(records, s)
	}
	if len(records) < 4 {
		t.Fatalf("watch stream produced %d records, want >= 4", len(records))
	}

	cfg := records[0].ProcessWatch
	if cfg.Enabled != true || cfg.CPUThreshold != 50 || cfg.Window != "40ms" {
		t.Fatalf("watch config = %+v, want enabled threshold 50 window 40ms", cfg)
	}

	activeAt := -1
	for i, rec := range records {
		if len(activeAlerts(rec.ProcessAlerts)) > 0 {
			activeAt = i
			break
		}
	}
	if activeAt < 0 {
		t.Fatal("no active alert appeared after the fixture process held above threshold")
	}
	// The first above-threshold observation must not alert before the window
	// elapses: every record before the alert (including the crossing sample)
	// stays alert-free.
	for i := 1; i < activeAt; i++ {
		if len(activeAlerts(records[i].ProcessAlerts)) > 0 {
			t.Fatalf("alert appeared at record %d before the window elapsed", i)
		}
	}
	if activeAt < 2 {
		t.Fatalf("alert at record %d leaves no pre-window crossing sample", activeAt)
	}
	alert := activeAlerts(records[activeAt].ProcessAlerts)[0]
	if alert.Threshold != 50 || alert.Window != "40ms" || alert.Status != "active" {
		t.Fatalf("alert = %+v, want active threshold 50 window 40ms", alert)
	}
	if alert.CPU < alert.Threshold {
		t.Fatalf("alert cpu %.2f below threshold %.2f", alert.CPU, alert.Threshold)
	}

	// After the stream drops back below, the later record must clear the alert.
	cleared := false
	for _, rec := range records[activeAt+1:] {
		if len(activeAlerts(rec.ProcessAlerts)) == 0 {
			cleared = true
			break
		}
	}
	if !cleared {
		t.Fatal("alert did not clear after the fixture process dropped below threshold")
	}
}

// ---- F101: ps fixture failure then recovery through the production JSON stream ----

func TestBatchF101WatchHelper(t *testing.T) {
	if os.Getenv("MOLE_BATCH_F101") == "" {
		t.Skip("f101 watch subprocess helper")
	}
	scenario := os.Getenv("MOLE_BATCH_F101")
	var calls atomic.Int32
	procs := func() (processSample, error) {
		n := calls.Add(1)
		// stale: success -> failure (reuse the cached sample, stale=true) -> recovery.
		if scenario == "stale" && n == 2 {
			return processSample{}, errors.New("process probe failed")
		}
		if scenario == "fail" {
			return processSample{}, errors.New("process probe failed")
		}
		if scenario == "recover" && n == 1 {
			return processSample{}, errors.New("process probe failed")
		}
		return processSample{parentsAvailable: true, processes: []ProcessInfo{
			{PID: 10, PPID: 1, State: "S", Name: "parent"},
			{PID: 201, PPID: 10, State: "Z", Name: "child"},
		}}, nil
	}
	batchInstallCommonStubs("", nil, procs)
	runWatchStdout(time.Second)
}

func TestBatchF101ProcessFailureOmitsSample(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestBatchF101WatchHelper$")
	cmd.Env = append(os.Environ(), "MOLE_BATCH_F101=fail", "HOME="+t.TempDir(), "MOLE_TEST_NO_AUTH=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()

	var records []MetricsSnapshot
	decoder := json.NewDecoder(stdout)
	for len(records) < 3 {
		var s MetricsSnapshot
		if err := decoder.Decode(&s); err != nil {
			break
		}
		records = append(records, s)
	}
	if len(records) < 2 {
		t.Fatalf("stream produced %d records, want >= 2", len(records))
	}
	// Failed probe: sample time / zombie count / parents are omitted, not zero.
	for i, rec := range records {
		if rec.ProcessCollectedAt != nil || rec.ZombieCount != nil || rec.ZombieParents != nil {
			t.Fatalf("record %d emitted an unmeasured process sample: %+v", i, rec)
		}
	}
}

func TestBatchF101ProcessRecoveryPublishesZombieSummary(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestBatchF101WatchHelper$")
	cmd.Env = append(os.Environ(), "MOLE_BATCH_F101=recover", "HOME="+t.TempDir(), "MOLE_TEST_NO_AUTH=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()

	var records []MetricsSnapshot
	decoder := json.NewDecoder(stdout)
	for len(records) < 3 {
		var s MetricsSnapshot
		if err := decoder.Decode(&s); err != nil {
			break
		}
		records = append(records, s)
	}
	if len(records) < 2 {
		t.Fatalf("stream produced %d records, want >= 2", len(records))
	}

	var recovered *MetricsSnapshot
	for i := range records {
		if records[i].ZombieCount != nil {
			recovered = &records[i]
			break
		}
	}
	if recovered == nil {
		t.Fatal("recovery did not publish a zombie summary after the probe succeeded")
	}
	if recovered.ProcessCollectedAt == nil || recovered.ProcessStale == nil || *recovered.ProcessStale {
		t.Fatalf("recovered sample flags wrong: %+v", recovered)
	}
	if recovered.ZombieCount == nil || *recovered.ZombieCount != 1 {
		t.Fatalf("zombie count = %+v, want 1", recovered.ZombieCount)
	}
	if len(recovered.ZombieParents) != 1 || recovered.ZombieParents[0].PID != 10 || recovered.ZombieParents[0].Count != 1 {
		t.Fatalf("zombie parents = %+v, want parent 10 with 1 zombie", recovered.ZombieParents)
	}
	if recovered.ZombieParentsComplete == nil || !*recovered.ZombieParentsComplete {
		t.Fatalf("attribution complete = %+v, want true", recovered.ZombieParentsComplete)
	}
}

func TestBatchF101StaleReuseThenRecover(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestBatchF101WatchHelper$")
	cmd.Env = append(os.Environ(), "MOLE_BATCH_F101=stale", "HOME="+t.TempDir(), "MOLE_TEST_NO_AUTH=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()

	var records []MetricsSnapshot
	decoder := json.NewDecoder(stdout)
	for len(records) < 4 {
		var s MetricsSnapshot
		if err := decoder.Decode(&s); err != nil {
			break
		}
		records = append(records, s)
	}

	var fresh, stale []*MetricsSnapshot
	for i := range records {
		r := &records[i]
		if r.ProcessStale == nil || r.ProcessCollectedAt == nil {
			continue
		}
		if *r.ProcessStale {
			stale = append(stale, r)
		} else {
			fresh = append(fresh, r)
		}
	}
	if len(fresh) < 2 || len(stale) < 1 {
		t.Fatalf("stream did not reach fresh/stale/fresh: fresh=%d stale=%d", len(fresh), len(stale))
	}

	first, recovered := fresh[0], fresh[len(fresh)-1]
	middle := stale[0]

	// First live sample: fresh timestamp, zombie summary published.
	if first.ZombieCount == nil || *first.ZombieCount != 1 {
		t.Fatalf("first sample zombie count = %+v, want 1", first.ZombieCount)
	}
	if first.ProcessCollectedAt == nil {
		t.Fatal("first sample missing collected_at")
	}

	// Failure sample: reuses the old sample time, flags stale=true, and carries
	// the cached zombie summary instead of publishing a measured zero.
	if middle.ProcessCollectedAt == nil || !middle.ProcessCollectedAt.Equal(*first.ProcessCollectedAt) {
		t.Fatalf("failure sample time %v did not reuse cached %v", middle.ProcessCollectedAt, first.ProcessCollectedAt)
	}
	if middle.ZombieCount == nil || *middle.ZombieCount != 1 {
		t.Fatalf("failure sample carried zombie count = %+v, want cached 1 (not zero)", middle.ZombieCount)
	}
	if len(middle.ZombieParents) != 1 || middle.ZombieParents[0].PID != 10 {
		t.Fatalf("failure sample parents = %+v, want cached parent 10", middle.ZombieParents)
	}

	// Recovery: a new sample time returns, stale clears, summary refreshes.
	if recovered.ProcessCollectedAt == nil || !recovered.ProcessCollectedAt.After(*first.ProcessCollectedAt) {
		t.Fatalf("recovery sample time %v did not advance past cached %v", recovered.ProcessCollectedAt, first.ProcessCollectedAt)
	}
	if recovered.ZombieCount == nil || *recovered.ZombieCount != 1 {
		t.Fatalf("recovery zombie count = %+v, want 1", recovered.ZombieCount)
	}
}

// ---- F102: fixture through the production network collector and render card ----

func TestBatchF102CollectRenderHelper(t *testing.T) {
	if os.Getenv("MOLE_BATCH_F102") == "" {
		t.Skip("f102 collect/render subprocess helper")
	}
	var calls atomic.Int32
	netCounters := func(bool) ([]gopsutilnet.IOCountersStat, error) {
		n := calls.Add(1)
		base := uint64(1_000_000)
		k := uint64(n - 1) // monotonic forward delta per sample
		return []gopsutilnet.IOCountersStat{
			{Name: "en0", BytesRecv: base + (30<<20)*k, BytesSent: base + (10<<20)*k},
			{Name: "utun4", BytesRecv: base + (2<<20)*k, BytesSent: base + (1<<20)*k},
			{Name: "utun7", BytesRecv: base, BytesSent: base},
		}, nil
	}
	// A blank field must not mask the routed tunnel on the following line.
	batchInstallCommonStubs("interface:\n  interface : utun4\n", netCounters, nil)
	// Fixture IPs only: do not let the real machine's interface addresses leak
	// into the hermetic collector output.
	interfaceIPsFunc = func() map[string]string {
		return map[string]string{"en0": "203.0.113.10", "utun4": "198.51.100.20"}
	}
	// Proxy/tunnel detection stubbed off: no real scutil or real utun scan.
	collectProxyFunc = func() ProxyStatus { return ProxyStatus{} }

	collector := NewCollector(ProcessWatchOptions{})
	collector.skipTUIUnused = true
	_, _ = collector.Collect() // prime interface counters
	data, err := collector.Collect()
	if code := writeJSONSnapshot(os.Stdout, os.Stderr, data, err); code != 0 {
		os.Exit(code)
	}

	card := renderNetworkCard(data.Network, data.NetworkHistory, data.Proxy, 40)
	// networkTotals relies on the unexported defaultTunnel hint, so compute it on
	// the live collector result before the JSON round trip; publish it as evidence
	// instead of recomputing from decoded rows.
	totalRx, totalTx := networkTotals(data.Network)
	flags := map[string]map[string]bool{}
	for _, row := range data.Network {
		flags[row.Name] = map[string]bool{"default_tunnel": row.defaultTunnel, "default_route": row.defaultRoute}
	}
	_ = json.NewEncoder(os.Stdout).Encode(map[string]any{
		"rendered_network_lines": card.lines,
		"fixture_source":         "collector seam fixture; no VPN/tunnel connected, physical carrier row retained alongside routed tunnel fixture",
		"routed_tunnel_fixture":  "utun4",
		"carrier_fixture":        "en0",
		"live_route_consumed":    false,
		"totals_rx":              totalRx,
		"totals_tx":              totalTx,
		"row_flags":              flags,
	})
}

func TestBatchF102NetworkCollectorRenderDedup(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestBatchF102CollectRenderHelper$")
	cmd.Env = append(os.Environ(), "MOLE_BATCH_F102=1", "HOME="+t.TempDir(), "MOLE_TEST_NO_AUTH=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()

	var snapshot MetricsSnapshot
	decoder := json.NewDecoder(stdout)
	if err := decoder.Decode(&snapshot); err != nil {
		t.Fatalf("first record is not the production JSON snapshot: %v", err)
	}
	var render struct {
		Lines             []string `json:"rendered_network_lines"`
		Fixture           string   `json:"fixture_source"`
		TunnelFixture     string   `json:"routed_tunnel_fixture"`
		CarrierFixture    string   `json:"carrier_fixture"`
		LiveRouteConsumed bool     `json:"live_route_consumed"`
		TotalsRx          float64  `json:"totals_rx"`
		TotalsTx          float64  `json:"totals_tx"`
		RowFlags          map[string]struct {
			DefaultTunnel bool `json:"default_tunnel"`
			DefaultRoute  bool `json:"default_route"`
		} `json:"row_flags"`
	}
	if err := decoder.Decode(&render); err != nil {
		t.Fatalf("second record is not the render evidence: %v", err)
	}

	if render.TunnelFixture != "utun4" || render.CarrierFixture != "en0" {
		t.Fatalf("fixture labels = tunnel %q carrier %q, want utun4/en0", render.TunnelFixture, render.CarrierFixture)
	}
	if render.LiveRouteConsumed {
		t.Fatal("evidence claims the live default route was consulted; this path is fixture-only")
	}

	byName := map[string]NetworkStatus{}
	for _, row := range snapshot.Network {
		byName[row.Name] = row
	}
	// Strict fixture/physical split: the only JSON rows are the injected tunnel
	// and its carrier fixture; no real machine interface leaks into the row set.
	for name := range byName {
		if name != "utun4" && name != "en0" {
			t.Fatalf("unexpected non-fixture interface %q in rows: %+v", name, snapshot.Network)
		}
	}
	// Per-interface rates retained: both the routed tunnel fixture and its
	// physical carrier appear in the JSON rows.
	tunnel, tunnelOK := byName["utun4"]
	carrier, carrierOK := byName["en0"]
	if !tunnelOK {
		t.Fatalf("routed tunnel fixture missing from JSON rows: %+v", snapshot.Network)
	}
	if !carrierOK {
		t.Fatalf("physical carrier row missing from JSON rows: %+v", snapshot.Network)
	}

	// Totals follow the routed tunnel, not carrier+tunnel folded together.
	// These totals were computed on the live collector result inside the helper.
	if delta := render.TotalsRx - tunnel.RxRateMBs; delta > 0.5 || render.TotalsRx < tunnel.RxRateMBs {
		t.Fatalf("total rx %.2f not tunnel-only %.2f", render.TotalsRx, tunnel.RxRateMBs)
	}
	if delta := render.TotalsTx - tunnel.TxRateMBs; delta > 0.5 || render.TotalsTx < tunnel.TxRateMBs {
		t.Fatalf("total tx %.2f not tunnel-only %.2f", render.TotalsTx, tunnel.TxRateMBs)
	}
	tunnelFlags, tunnelFlagsOK := render.RowFlags["utun4"]
	carrierFlags, carrierFlagsOK := render.RowFlags["en0"]
	if !tunnelFlagsOK || !tunnelFlags.DefaultTunnel || !tunnelFlags.DefaultRoute {
		t.Fatalf("utun4 flags = %+v, want default tunnel + route", render.RowFlags)
	}
	if !carrierFlagsOK || carrierFlags.DefaultTunnel || carrierFlags.DefaultRoute {
		t.Fatalf("en0 flags = %+v, want plain carrier (no route/tunnel flag)", render.RowFlags)
	}
	// The carrier keeps its own independent rate in the rows even though the
	// totals do not fold it in.
	if carrier.RxRateMBs < 100 || carrier.TxRateMBs < 30 {
		t.Fatalf("carrier fixture row rate rx=%.2f tx=%.2f, want independent nonzero", carrier.RxRateMBs, carrier.TxRateMBs)
	}
	// Rates are forward deltas over the clamped sample interval.
	if tunnel.RxRateMBs < 10 || tunnel.TxRateMBs < 3 {
		t.Fatalf("tunnel fixture rate rx=%.2f tx=%.2f, want nonzero", tunnel.RxRateMBs, tunnel.TxRateMBs)
	}
	// IPs must be the fixture documentation-range addresses, never the real
	// machine's interface addresses.
	if tunnel.IP != "198.51.100.20" || carrier.IP != "203.0.113.10" {
		t.Fatalf("fixture IPs absent/leaked: tunnel=%q carrier=%q", tunnel.IP, carrier.IP)
	}
	if render.Fixture == "" {
		t.Fatal("render evidence did not retain the physical/fixture distinction")
	}
	if len(render.Lines) == 0 {
		t.Fatal("network card rendered no lines")
	}
	renderText := strings.Join(render.Lines, "\n")
	// By production design the card IP line follows the routed physical
	// carrier; the tunnel address is kept only in the JSON row, not on the card.
	if !strings.Contains(renderText, "203.0.113.10") {
		t.Fatalf("rendered card did not show the carrier fixture IP: %q", renderText)
	}
	if strings.Contains(renderText, "198.51.100.20") {
		t.Fatalf("rendered card leaked the tunnel fixture IP: %q", renderText)
	}
	if strings.Contains(renderText, "Tunnel") {
		t.Fatalf("rendered card showed a proxy/tunnel label from real detection: %q", renderText)
	}
}
