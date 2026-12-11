package main

import (
	"encoding/json"
	"math"
	"testing"
)

// F044 · 健康分扣分明细。fixtures 锁定：原分值/文案不变、硬上限是否生效、
// 各因素扣分、快快照/旧快照下不可用因素不被冒充为正常。不读宿主指标。
// 期望值按评分公式独立手算，不只与 wrapper 自比。

func explain(
	cpu CPUStatus, mem MemoryStatus, disks []DiskStatus, diskIO DiskIOStatus,
	thermal ThermalStatus, batteries []BatteryStatus, uptime uint64,
) (int, string, HealthExplanation) {
	return calculateHealthScoreWithExplanation(cpu, mem, disks, diskIO, thermal, batteries, uptime)
}

func factorByKind(f HealthExplanation, kind HealthFactorKind) HealthFactorEntry {
	for _, e := range f.Factors {
		if e.Kind == kind {
			return e
		}
	}
	return HealthFactorEntry{}
}

func capByKind(f HealthExplanation, kind string) HealthCapRecord {
	for _, c := range f.Caps {
		if c.Kind == kind {
			return c
		}
	}
	return HealthCapRecord{}
}

// deductionValue 返回因素扣分；nil（未核验/缺项）返回 NaN，调用方必须先判 nil。
func deductionValue(f HealthFactorEntry) float64 {
	if f.Deduction == nil {
		return math.NaN()
	}
	return *f.Deduction
}

// healthAlmostEqual 为 F044 独立比较器，不依赖共享测试 helper。fixture 期望值
// 独立手算并保留四位小数，epsilon 只覆盖手算舍入，不放宽评分语义。
func healthAlmostEqual(got, want float64) bool {
	return math.Abs(got-want) <= 0.00015
}

func TestHealthExplanationPerfectSnapshotHandComputed(t *testing.T) {
	// 手算：所有因素在阈值内，无扣分 → 100 / Excellent。
	score, msg, ex := explain(
		CPUStatus{Usage: 10},
		MemoryStatus{UsedPercent: 20, Pressure: "normal"},
		[]DiskStatus{{UsedPercent: 30, SmartStatus: smartStatusVerified}},
		DiskIOStatus{ReadRate: 5, WriteRate: 5},
		ThermalStatus{CPUTemp: 40},
		nil, 0,
	)

	if score != 100 || msg != "Excellent" {
		t.Fatalf("perfect snapshot = %d %q, want 100 Excellent", score, msg)
	}
	if ex.Score != 100 || ex.Message != "Excellent" {
		t.Fatalf("explanation = %d %q", ex.Score, ex.Message)
	}
	if len(ex.Caps) != 0 {
		t.Errorf("perfect snapshot caps = %v, want none", ex.Caps)
	}

	// 已采集因素扣分为 0；空电池/无 uptime 均 unavailable，deduction 为 nil。
	for _, f := range ex.Factors {
		switch f.State {
		case healthFactorAvailable:
			if deductionValue(f) != 0 {
				t.Errorf("available factor %s deduction = %v, want 0", f.Kind, deductionValue(f))
			}
		default:
			if f.Deduction != nil {
				t.Errorf("factor %s state %s deduction = %v, want nil", f.Kind, f.State, *f.Deduction)
			}
			if f.Severity == "ok" {
				t.Errorf("factor %s unavailable but severity ok", f.Kind)
			}
		}
	}
	if b := factorByKind(ex, healthFactorBattery); b.State != healthFactorUnavailable || b.Deduction != nil {
		t.Errorf("unverified empty battery = %+v", b)
	}
	if u := factorByKind(ex, healthFactorUptime); u.State != healthFactorUnavailable || u.Deduction != nil {
		t.Errorf("missing uptime = %+v", u)
	}
}

func TestHealthExplanationHeavyIssuesHandComputed(t *testing.T) {
	// 手算各因素扣分：
	// CPU 95: 30*(95-50)/50 = 27
	// Mem 95: 25*(95-70)/30 ≈ 20.8333；压力 critical: -15
	// Disk 98: 20*(98-80)/20 = 18
	// Thermal 90: 15；IO 200: 10
	// 原始合计 100-27-20.8333-15-18-15-10 ≈ -5.83 → 封底 0。
	cpu := CPUStatus{Usage: 95}
	mem := MemoryStatus{UsedPercent: 95, Pressure: "critical"}
	disks := []DiskStatus{{UsedPercent: 98}}
	io := DiskIOStatus{ReadRate: 120, WriteRate: 80}
	thermal := ThermalStatus{CPUTemp: 90}

	score, msg, ex := explain(cpu, mem, disks, io, thermal, nil, 0)
	if score != 0 {
		t.Fatalf("heavy score = %d, want 0", score)
	}

	wantDeductions := map[HealthFactorKind]float64{
		healthFactorCPU:            27,
		healthFactorMemory:         20.8333,
		healthFactorMemoryPressure: 15,
		healthFactorDisk:           18,
		healthFactorThermal:        15,
		healthFactorDiskIO:         10,
	}
	for kind, want := range wantDeductions {
		f := factorByKind(ex, kind)
		if f.Deduction == nil || !healthAlmostEqual(deductionValue(f), want) {
			t.Errorf("factor %s deduction = %v, want %.4f", kind, deductionValue(f), want)
		}
	}
	for _, wantIssue := range []string{"High CPU", "High Memory", "Critical Memory", "Disk Almost Full", "Overheating", "Heavy Disk IO"} {
		if !containsIssue(ex, wantIssue) {
			t.Errorf("message %q missing issue %q", msg, wantIssue)
		}
	}
	if floor := capByKind(ex, "floor"); floor.Bound != 0 || !floor.Applied {
		t.Errorf("floor cap = %+v, want bound 0 applied", floor)
	}
}

func containsIssue(ex HealthExplanation, issue string) bool {
	for _, f := range ex.Factors {
		if f.Issue == issue {
			return true
		}
	}
	return false
}

func TestHealthExplanationSmartCapAppliedAt44(t *testing.T) {
	// 手算：其余因素无扣分， failing SMART 把分值封到 44。
	disks := []DiskStatus{
		{UsedPercent: 30, SmartStatus: smartStatusVerified},
		{UsedPercent: 20, SmartStatus: smartStatusFailing},
	}
	score, msg, ex := explain(
		CPUStatus{Usage: 10}, MemoryStatus{UsedPercent: 20, Pressure: "normal"},
		disks, DiskIOStatus{ReadRate: 5, WriteRate: 5},
		ThermalStatus{CPUTemp: 40}, nil, 0,
	)
	if score != 44 {
		t.Fatalf("failing SMART score = %d, want 44", score)
	}
	cap := capByKind(ex, "smart_failing")
	if cap.Bound != 44 || !cap.Applied {
		t.Fatalf("smart cap = %+v, want bound 44 applied", cap)
	}
	if s := factorByKind(ex, healthFactorDiskSmart); s.Severity != "danger" || s.Issue != "Disk SMART Failing" {
		t.Fatalf("smart factor = %+v", s)
	}
	if !containsIssue(ex, "Disk SMART Failing") {
		t.Fatalf("message %q missing SMART issue", msg)
	}
}

func TestHealthExplanationSmartCapRecordedButNotAppliedWhenAlreadyBelow44(t *testing.T) {
	// CPU/内存/压力/磁盘在 SMART 判定之前已把分值压到 44 以下；SMART 封顶
	// 规则仍要记录，但本次不生效。注意原评分顺序：SMART 封顶发生在温度、
	// IO、电池、运行时长扣分之前。
	// 手算 SMART 判定前：CPU 100 扣 30，Mem 100 扣 25，压力 critical 扣 15，
	// Disk 100 扣 20 → 剩余 10，低于 44，封顶不生效。
	disks := []DiskStatus{{UsedPercent: 100, SmartStatus: smartStatusFailing}}
	score, _, ex := explain(
		CPUStatus{Usage: 100},
		MemoryStatus{UsedPercent: 100, Pressure: "critical"},
		disks,
		DiskIOStatus{ReadRate: 120, WriteRate: 80},
		ThermalStatus{CPUTemp: 90},
		nil, 0,
	)
	if score > 44 {
		t.Fatalf("final score %d expected <=44 for this fixture", score)
	}
	cap := capByKind(ex, "smart_failing")
	if cap.Bound != 44 {
		t.Fatalf("smart cap bound = %d, want 44", cap.Bound)
	}
	if cap.Applied {
		t.Fatalf("smart cap applied = true, want false when score already below 44")
	}
}

func TestHealthExplanationFloorClampAppliedAtZero(t *testing.T) {
	score, _, ex := explain(
		CPUStatus{Usage: 100},
		MemoryStatus{UsedPercent: 100, Pressure: "critical"},
		[]DiskStatus{{UsedPercent: 100}},
		DiskIOStatus{ReadRate: 120, WriteRate: 80},
		ThermalStatus{CPUTemp: 90},
		[]BatteryStatus{{CycleCount: 300, Capacity: 55, Health: "Replace Now"}},
		15*86400,
	)
	if score != 0 {
		t.Fatalf("extreme score = %d, want 0", score)
	}
	floor := capByKind(ex, "floor")
	if floor.Bound != 0 || !floor.Applied {
		t.Fatalf("floor cap = %+v, want bound 0 applied", floor)
	}
}

func TestHealthExplanationFastSnapshotLeavesFactorsUnavailable(t *testing.T) {
	// 快快照：空电池、无温度、无磁盘、无压力标注、无 uptime。这些因素必须
	// 保持 unavailable，deduction 为 nil，也不被标成正常。
	_, _, ex := explain(
		CPUStatus{Usage: 10},
		MemoryStatus{UsedPercent: 30},
		nil,
		DiskIOStatus{ReadRate: 5, WriteRate: 5},
		ThermalStatus{},
		nil, 0,
	)

	cases := map[HealthFactorKind]HealthFactorState{
		healthFactorMemoryPressure: healthFactorUnavailable,
		healthFactorDisk:           healthFactorUnavailable,
		healthFactorDiskSmart:      healthFactorUnavailable,
		healthFactorThermal:        healthFactorUnavailable,
		healthFactorBattery:        healthFactorUnavailable,
		healthFactorUptime:         healthFactorUnavailable,
	}
	for kind, wantState := range cases {
		f := factorByKind(ex, kind)
		if f.State != wantState {
			t.Errorf("factor %s state = %q, want %q", kind, f.State, wantState)
		}
		if f.Deduction != nil {
			t.Errorf("factor %s deduction = %v, want nil", kind, *f.Deduction)
		}
		if f.Severity == "ok" {
			t.Errorf("factor %s unavailable but severity ok", kind)
		}
	}
}

func TestHealthExplanationZeroBodyCPUMemoryIOStayUnavailable(t *testing.T) {
	// 探针失败回传空结构：CPU/内存/IO 零体无独立采集证据，归 unavailable，
	// deduction 为 nil，不标 ok；原评分对零体本就不扣分，分值不变。
	score, _, ex := explain(CPUStatus{}, MemoryStatus{}, nil, DiskIOStatus{}, ThermalStatus{}, nil, 0)
	if score != 100 {
		t.Fatalf("zero-body score = %d, want 100", score)
	}
	for _, kind := range []HealthFactorKind{
		healthFactorCPU, healthFactorMemory, healthFactorDiskIO,
	} {
		f := factorByKind(ex, kind)
		if f.State != healthFactorUnavailable {
			t.Errorf("factor %s state = %q, want unavailable", kind, f.State)
		}
		if f.Deduction != nil {
			t.Errorf("factor %s deduction = %v, want nil", kind, *f.Deduction)
		}
		if f.Severity == "ok" {
			t.Errorf("factor %s zero body but severity ok", kind)
		}
	}
}

func TestHealthExplanationIdleButCollectedFactorsStayAvailable(t *testing.T) {
	// 有采集证据的空闲读数：核心数/总量已解析，因素仍 available，扣分为 0。
	_, _, ex := explain(
		CPUStatus{LogicalCPU: 10, CoreCount: 10},
		MemoryStatus{Total: 16 << 30, Used: 4 << 30, Available: 12 << 30, UsedPercent: 25},
		nil,
		DiskIOStatus{},
		ThermalStatus{CPUTemp: 40},
		nil, 3600,
	)
	if f := factorByKind(ex, healthFactorCPU); f.State != healthFactorAvailable || deductionValue(f) != 0 {
		t.Errorf("collected idle CPU = %+v", f)
	}
	if f := factorByKind(ex, healthFactorMemory); f.State != healthFactorAvailable || deductionValue(f) != 0 {
		t.Errorf("collected idle memory = %+v", f)
	}
	// IO 零速率仍无证据，保持 unavailable。
	if f := factorByKind(ex, healthFactorDiskIO); f.State != healthFactorUnavailable {
		t.Errorf("zero-rate IO = %+v", f)
	}
}

func TestHealthExplanationLegacyZeroValuesDoNotFabricateHealth(t *testing.T) {
	// 旧 schema / 空快照：零值不代表正常读数。
	_, msg, ex := explain(CPUStatus{}, MemoryStatus{}, nil, DiskIOStatus{}, ThermalStatus{}, nil, 0)
	if msg != "Excellent" {
		t.Fatalf("legacy empty message = %q, want Excellent", msg)
	}
	for _, f := range ex.Factors {
		if f.Issue != "" {
			t.Errorf("legacy empty factor %s carries issue %q", f.Kind, f.Issue)
		}
		if f.State != healthFactorAvailable && f.Deduction != nil {
			t.Errorf("legacy factor %s deduction = %v, want nil", f.Kind, *f.Deduction)
		}
	}
}

func TestHealthExplanationFactorDeductionsHandComputed(t *testing.T) {
	base := func() (CPUStatus, MemoryStatus, []DiskStatus, DiskIOStatus, ThermalStatus) {
		return CPUStatus{Usage: 10},
			MemoryStatus{UsedPercent: 20},
			[]DiskStatus{{UsedPercent: 30, SmartStatus: smartStatusVerified}},
			DiskIOStatus{ReadRate: 5, WriteRate: 5},
			ThermalStatus{CPUTemp: 40}
	}

	t.Run("memory pressure warn deducts 5", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		mem.Pressure = "warn"
		score, _, ex := explain(cpu, mem, disks, io, th, nil, 0)
		if score != 95 {
			t.Fatalf("pressure warn score = %d, want 95", score)
		}
		f := factorByKind(ex, healthFactorMemoryPressure)
		if f.Deduction == nil || deductionValue(f) != memPressureWarnPenalty ||
			f.Severity != "warn" || f.Issue != "Memory Pressure" {
			t.Errorf("pressure warn = %+v", f)
		}
	})

	t.Run("memory pressure critical deducts 15", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		mem.Pressure = "critical"
		score, _, ex := explain(cpu, mem, disks, io, th, nil, 0)
		if score != 85 {
			t.Fatalf("pressure critical score = %d, want 85", score)
		}
		f := factorByKind(ex, healthFactorMemoryPressure)
		if f.Deduction == nil || deductionValue(f) != memPressureCritPenalty ||
			f.Severity != "danger" || f.Issue != "Critical Memory" {
			t.Errorf("pressure critical = %+v", f)
		}
	})

	t.Run("battery warn deducts 2", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		batts := []BatteryStatus{{CycleCount: 1001, Capacity: 85}}
		score, _, ex := explain(cpu, mem, disks, io, th, batts, 0)
		if score != 98 {
			t.Fatalf("battery warn score = %d, want 98", score)
		}
		f := factorByKind(ex, healthFactorBattery)
		if f.Deduction == nil || deductionValue(f) != 2 || f.Severity != "warn" {
			t.Errorf("battery warn = %+v", f)
		}
	})

	t.Run("battery danger service deducts 5", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		batts := []BatteryStatus{{CycleCount: 300, Capacity: 82, Health: "Service Recommended"}}
		score, msg, ex := explain(cpu, mem, disks, io, th, batts, 0)
		if score != 95 || msg != "Excellent: Battery Service Soon" {
			t.Fatalf("battery service = %d %q", score, msg)
		}
		f := factorByKind(ex, healthFactorBattery)
		if f.Deduction == nil || deductionValue(f) != 5 ||
			f.Severity != "danger" || f.Issue != "Battery Service Soon" {
			t.Errorf("battery danger = %+v", f)
		}
	})

	t.Run("battery unknown capacity keeps deduction nil", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		batts := []BatteryStatus{{CycleCount: 100, Capacity: 0}}
		score, _, ex := explain(cpu, mem, disks, io, th, batts, 0)
		if score != 100 {
			t.Fatalf("battery unknown score = %d, want 100", score)
		}
		f := factorByKind(ex, healthFactorBattery)
		if f.Deduction != nil || f.Severity != "unknown" || f.State != healthFactorAvailable {
			t.Errorf("battery unknown = %+v", f)
		}
	})

	t.Run("uptime warn deducts 1", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		score, _, ex := explain(cpu, mem, disks, io, th, nil, 8*86400)
		if score != 99 {
			t.Fatalf("uptime warn score = %d, want 99", score)
		}
		f := factorByKind(ex, healthFactorUptime)
		if f.Deduction == nil || deductionValue(f) != 1 || f.Severity != "warn" {
			t.Errorf("uptime warn = %+v", f)
		}
	})

	t.Run("uptime danger deducts 3", func(t *testing.T) {
		cpu, mem, disks, io, th := base()
		score, msg, ex := explain(cpu, mem, disks, io, th, nil, 15*86400)
		if score != 97 {
			t.Fatalf("uptime danger score = %d, want 97", score)
		}
		if !containsIssue(ex, "Restart Recommended") {
			t.Fatalf("message %q missing restart issue", msg)
		}
		f := factorByKind(ex, healthFactorUptime)
		if f.Deduction == nil || deductionValue(f) != 3 ||
			f.Severity != "danger" || f.Issue != "Restart Recommended" {
			t.Errorf("uptime danger = %+v", f)
		}
	})
}

func TestHealthExplanationMixedWarnFixtureHandComputed(t *testing.T) {
	// 全部落在 warn 段的混合 fixture，扣分按公式独立手算：
	// CPU 60:   15*(60-50)/35        ≈ 4.2857
	// Mem 80:   12.5*(80-70)/18      ≈ 6.9444
	// Disk 85:  10*(85-80)/13        ≈ 3.8462
	// IO 100:   10*(100-50)/100      = 5
	// Thermal 75: 15*(75-65)/20      = 7.5
	// 原始 ≈ 72.42 → 72，Good。
	_, _, ex := explain(
		CPUStatus{Usage: 60},
		MemoryStatus{UsedPercent: 80, Pressure: "normal"},
		[]DiskStatus{{UsedPercent: 85, SmartStatus: smartStatusVerified}},
		DiskIOStatus{ReadRate: 50, WriteRate: 50},
		ThermalStatus{CPUTemp: 75},
		[]BatteryStatus{{CycleCount: 100, Capacity: 98, Health: "Normal"}},
		3600,
	)

	want := map[HealthFactorKind]float64{
		healthFactorCPU:            4.2857,
		healthFactorMemory:         6.9444,
		healthFactorMemoryPressure: 0,
		healthFactorDisk:           3.8462,
		healthFactorDiskSmart:      0,
		healthFactorThermal:        7.5,
		healthFactorDiskIO:         5,
		healthFactorBattery:        0,
		healthFactorUptime:         0,
	}
	for kind, wantValue := range want {
		f := factorByKind(ex, kind)
		if f.Deduction == nil {
			t.Errorf("factor %s deduction nil, want %.4f", kind, wantValue)
			continue
		}
		if !healthAlmostEqual(deductionValue(f), wantValue) {
			t.Errorf("factor %s deduction = %.4f, want %.4f", kind, deductionValue(f), wantValue)
		}
	}
	if ex.Score != 72 || ex.Message != "Good" {
		t.Errorf("mixed warn = %d %q, want 72 Good", ex.Score, ex.Message)
	}
}

func TestHealthExplanationReconcilesAcrossFixtures(t *testing.T) {
	// 并行锁定：详细函数与既有 wrapper 分值/文案一致；同时按非 nil 扣分
	// 重算原始分并受上限约束，解释账目能对上最终分值。
	fixtures := []struct {
		name      string
		cpu       CPUStatus
		mem       MemoryStatus
		disks     []DiskStatus
		io        DiskIOStatus
		thermal   ThermalStatus
		batteries []BatteryStatus
		uptime    uint64
	}{
		{"perfect", CPUStatus{Usage: 10}, MemoryStatus{UsedPercent: 20, Pressure: "normal"},
			[]DiskStatus{{UsedPercent: 30}}, DiskIOStatus{ReadRate: 5, WriteRate: 5},
			ThermalStatus{CPUTemp: 40}, nil, 0},
		{"heavy", CPUStatus{Usage: 95}, MemoryStatus{UsedPercent: 95, Pressure: "critical"},
			[]DiskStatus{{UsedPercent: 98}}, DiskIOStatus{ReadRate: 120, WriteRate: 80},
			ThermalStatus{CPUTemp: 90}, nil, 0},
		{"smart failing", CPUStatus{Usage: 10}, MemoryStatus{UsedPercent: 20},
			[]DiskStatus{{UsedPercent: 30, SmartStatus: smartStatusFailing}},
			DiskIOStatus{ReadRate: 5, WriteRate: 5}, ThermalStatus{CPUTemp: 40}, nil, 0},
		{"legacy empty", CPUStatus{}, MemoryStatus{}, nil, DiskIOStatus{}, ThermalStatus{}, nil, 0},
		{"battery and uptime", CPUStatus{Usage: 10}, MemoryStatus{UsedPercent: 20},
			[]DiskStatus{{UsedPercent: 30}}, DiskIOStatus{ReadRate: 5, WriteRate: 5},
			ThermalStatus{CPUTemp: 40},
			[]BatteryStatus{{CycleCount: 1001, Capacity: 75}}, 15 * 86400},
	}

	for _, fx := range fixtures {
		t.Run(fx.name, func(t *testing.T) {
			score, msg, ex := explain(fx.cpu, fx.mem, fx.disks, fx.io, fx.thermal, fx.batteries, fx.uptime)
			wantScore, wantMsg := calculateHealthScore(fx.cpu, fx.mem, fx.disks, fx.io, fx.thermal, fx.batteries, fx.uptime)
			if score != wantScore || msg != wantMsg {
				t.Fatalf("detailed = (%d, %q), wrapper = (%d, %q)", score, msg, wantScore, wantMsg)
			}

			var deductions float64
			for _, f := range ex.Factors {
				if f.Deduction != nil {
					deductions += *f.Deduction
				}
			}
			raw := 100 - deductions
			for _, c := range ex.Caps {
				if c.Kind == "smart_failing" && c.Applied && raw > float64(c.Bound) {
					raw = float64(c.Bound)
				}
			}
			if raw < 0 {
				raw = 0
			}
			if raw > 100 {
				raw = 100
			}
			if math.Abs(raw-float64(score)) > 0.01 {
				t.Errorf("reconciliation: raw %.2f != score %d (deductions %.2f)", raw, score, deductions)
			}
		})
	}
}

func TestHealthExplanationJSONContractRoundTrips(t *testing.T) {
	_, _, ex := explain(
		CPUStatus{Usage: 95},
		MemoryStatus{UsedPercent: 95, Pressure: "critical"},
		[]DiskStatus{{UsedPercent: 98, SmartStatus: smartStatusFailing}},
		DiskIOStatus{ReadRate: 120, WriteRate: 80},
		ThermalStatus{CPUTemp: 90},
		[]BatteryStatus{{CycleCount: 300, Capacity: 82, Health: "Service Recommended"}},
		15*86400,
	)

	data, err := json.Marshal(ex)
	if err != nil {
		t.Fatalf("marshal explanation: %v", err)
	}
	var raw map[string]any
	if err := json.Unmarshal(data, &raw); err != nil {
		t.Fatalf("unmarshal explanation: %v", err)
	}
	for _, key := range []string{"score", "message", "factors", "caps"} {
		if _, ok := raw[key]; !ok {
			t.Errorf("explanation JSON missing key %q", key)
		}
	}

	var decoded HealthExplanation
	if err := json.Unmarshal(data, &decoded); err != nil {
		t.Fatalf("round-trip unmarshal: %v", err)
	}
	if decoded.Score != ex.Score || decoded.Message != ex.Message {
		t.Errorf("round-trip score/message = (%d, %q), want (%d, %q)",
			decoded.Score, decoded.Message, ex.Score, ex.Message)
	}
	if len(decoded.Factors) != len(ex.Factors) || len(decoded.Caps) != len(ex.Caps) {
		t.Errorf("round-trip counts factors=%d/%d caps=%d/%d",
			len(decoded.Factors), len(ex.Factors), len(decoded.Caps), len(ex.Caps))
	}

	// 未核验因素的 deduction 在 JSON 中缺省，不输出 0。
	for _, f := range decoded.Factors {
		if f.State != healthFactorAvailable && f.Deduction != nil {
			t.Errorf("factor %s state %s carries deduction %v in JSON", f.Kind, f.State, *f.Deduction)
		}
	}

	// 因素与上限的机器键固定，供桌面端按键渲染。
	factorKinds := map[string]bool{}
	for _, f := range decoded.Factors {
		factorKinds[string(f.Kind)] = true
	}
	for _, want := range []HealthFactorKind{
		healthFactorCPU, healthFactorMemory, healthFactorMemoryPressure,
		healthFactorDisk, healthFactorDiskSmart, healthFactorThermal,
		healthFactorDiskIO, healthFactorBattery, healthFactorUptime,
	} {
		if !factorKinds[string(want)] {
			t.Errorf("factor %s missing from JSON", want)
		}
	}
}

func TestHealthExplanationUnavailableSmartStatusDoesNotDanger(t *testing.T) {
	for _, status := range []string{smartStatusUnsupported, smartStatusUnknown, smartStatusVerified} {
		_, _, ex := explain(
			CPUStatus{Usage: 10}, MemoryStatus{UsedPercent: 20, Pressure: "normal"},
			[]DiskStatus{{UsedPercent: 30, SmartStatus: status}},
			DiskIOStatus{ReadRate: 5, WriteRate: 5}, ThermalStatus{CPUTemp: 40}, nil, 0,
		)
		s := factorByKind(ex, healthFactorDiskSmart)
		if s.Severity == "danger" {
			t.Errorf("SMART %q must not be danger: %+v", status, s)
		}
		if capByKind(ex, "smart_failing").Bound != 0 {
			t.Errorf("SMART %q must not record failing cap", status)
		}
	}
}
