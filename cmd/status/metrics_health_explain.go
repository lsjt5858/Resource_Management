package main

import "strings"

// F044 · 健康分扣分明细解释模型。
//
// 本文件只把 `calculateHealthScore` 同一评分过程的真实因素拆开记录：每一项
// 扣分、硬上限（SMART 故障封顶 44、0/100 钳制）、因素可用性与既有
// CLI 问题文案。分值、阈值、权重与文案全部复用 metrics_health.go 中的既有
// 定义，不新增诊断，也不从缺失数据推断异常或正常；可用性存疑的因素标记为
// unavailable / absent，不冒充已采集。
//
// 评分结果仍由 `calculateHealthScore` 对外提供；本文件的详细函数与其逐块
// 对齐，测试锁定两者分值与文案一致。

// HealthFactorState 表示一个评分因素是否参与了本次评分。
type HealthFactorState string

const (
	// healthFactorAvailable：因素已采集并参与评分。
	healthFactorAvailable HealthFactorState = "available"
	// healthFactorUnavailable：因素未采集或不可核验；不据此判异常或正常。
	healthFactorUnavailable HealthFactorState = "unavailable"
	// healthFactorAbsent：本机确认没有该硬件。当前采集器无法区分“无硬件”与
	// “探针失败/未采集”，F044 路径不输出 absent，保留状态键供后续显式判定。
	healthFactorAbsent HealthFactorState = "absent"
)

// HealthFactorKind 是稳定的因素机器键，供桌面端按键渲染，不随文案变化。
type HealthFactorKind string

const (
	healthFactorCPU            HealthFactorKind = "cpu"
	healthFactorMemory         HealthFactorKind = "memory"
	healthFactorMemoryPressure HealthFactorKind = "memory_pressure"
	healthFactorDisk           HealthFactorKind = "disk"
	healthFactorDiskSmart      HealthFactorKind = "disk_smart"
	healthFactorThermal        HealthFactorKind = "thermal"
	healthFactorDiskIO         HealthFactorKind = "disk_io"
	healthFactorBattery        HealthFactorKind = "battery"
	healthFactorUptime         HealthFactorKind = "uptime"
)

// HealthFactorEntry 记录单个因素在本次评分中的扣分、可用性与既有问题文案。
type HealthFactorEntry struct {
	Kind HealthFactorKind `json:"kind"`
	// State: available / unavailable / absent。
	State HealthFactorState `json:"state"`
	// Deduction 本因素扣掉的分值。因素已采集时为数值（无扣分为 0）；
	// unavailable / absent 时为 nil，不得渲染成“无扣分”或正常。
	Deduction *float64 `json:"deduction,omitempty"`
	// Severity: ok / warn / danger / unknown。unknown 不得按正常展示。
	Severity string `json:"severity"`
	// Issue 既有 CLI 问题文案，原样复用；无问题时为空。
	Issue string `json:"issue,omitempty"`
}

// HealthCapRecord 记录一条硬上限规则是否在本次评分中真正生效。
type HealthCapRecord struct {
	// Kind: smart_failing / floor / ceiling。
	Kind string `json:"kind"`
	// Bound 封顶或封底分值。
	Bound int `json:"bound"`
	// Applied 规则本次是否真正约束了分值；未生效也要保留记录。
	Applied bool `json:"applied"`
	// Reason 对应既有问题文案，可空。
	Reason string `json:"reason,omitempty"`
}

// HealthExplanation 是健康分的逐因素解释，随快照一并输出。
type HealthExplanation struct {
	Score   int                 `json:"score"`
	Message string              `json:"message"`
	Factors []HealthFactorEntry `json:"factors"`
	Caps    []HealthCapRecord   `json:"caps"`
}

func healthDeduction(value float64) *float64 {
	return &value
}

// calculateHealthScoreWithExplanation 与 calculateHealthScore 执行同一评分
// 过程，同时返回逐因素解释。入参与返回分值、文案与原函数严格一致。
func calculateHealthScoreWithExplanation(
	cpu CPUStatus,
	mem MemoryStatus,
	disks []DiskStatus,
	diskIO DiskIOStatus,
	thermal ThermalStatus,
	batteries []BatteryStatus,
	uptimeSecs uint64,
) (int, string, HealthExplanation) {
	score := 100.0
	issues := []string{}
	var factors []HealthFactorEntry
	var caps []HealthCapRecord

	// CPU penalty.
	cpuPenalty := 0.0
	cpuSeverity := "ok"
	if cpu.Usage > cpuNormalThreshold {
		if cpu.Usage > cpuHighThreshold {
			cpuPenalty = healthCPUWeight * (cpu.Usage - cpuNormalThreshold) / (100 - cpuNormalThreshold)
			cpuSeverity = "danger"
		} else {
			cpuPenalty = (healthCPUWeight / 2) * (cpu.Usage - cpuNormalThreshold) / (cpuHighThreshold - cpuNormalThreshold)
			cpuSeverity = "warn"
		}
	}
	score -= cpuPenalty
	cpuIssue := ""
	if cpu.Usage > cpuHighThreshold {
		cpuIssue = "High CPU"
		issues = append(issues, cpuIssue)
	}
	// 独立采集证据：占用非零或核心数已解析；零体（探针失败回传空结构）归
	// unavailable，不冒充已采集。评分扣分仍按原公式计算，此处只标注可用性。
	cpuEntry := HealthFactorEntry{
		Kind: healthFactorCPU, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if cpu.Usage != 0 || cpu.LogicalCPU > 0 || cpu.CoreCount > 0 {
		cpuEntry.State = healthFactorAvailable
		cpuEntry.Deduction = healthDeduction(cpuPenalty)
		cpuEntry.Severity = cpuSeverity
		cpuEntry.Issue = cpuIssue
	}
	factors = append(factors, cpuEntry)

	// Memory penalty.
	memPenalty := 0.0
	memSeverity := "ok"
	if mem.UsedPercent > memNormalThreshold {
		if mem.UsedPercent > memHighThreshold {
			memPenalty = healthMemWeight * (mem.UsedPercent - memNormalThreshold) / (100 - memNormalThreshold)
			memSeverity = "danger"
		} else {
			memPenalty = (healthMemWeight / 2) * (mem.UsedPercent - memNormalThreshold) / (memHighThreshold - memNormalThreshold)
			memSeverity = "warn"
		}
	}
	score -= memPenalty
	memIssue := ""
	if mem.UsedPercent > memHighThreshold {
		memIssue = "High Memory"
		issues = append(issues, memIssue)
	}
	// 独立采集证据：总量/已用/可用/占用率任一非零；零体归 unavailable。
	memEntry := HealthFactorEntry{
		Kind: healthFactorMemory, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if mem.Total > 0 || mem.Used > 0 || mem.Available > 0 || mem.UsedPercent != 0 {
		memEntry.State = healthFactorAvailable
		memEntry.Deduction = healthDeduction(memPenalty)
		memEntry.Severity = memSeverity
		memEntry.Issue = memIssue
	}
	factors = append(factors, memEntry)

	// Memory pressure penalty.
	pressureEntry := HealthFactorEntry{
		Kind: healthFactorMemoryPressure, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	switch mem.Pressure {
	case "warn":
		score -= memPressureWarnPenalty
		issues = append(issues, "Memory Pressure")
		pressureEntry = HealthFactorEntry{
			Kind: healthFactorMemoryPressure, State: healthFactorAvailable,
			Deduction: healthDeduction(memPressureWarnPenalty), Severity: "warn", Issue: "Memory Pressure",
		}
	case "critical":
		score -= memPressureCritPenalty
		issues = append(issues, "Critical Memory")
		pressureEntry = HealthFactorEntry{
			Kind: healthFactorMemoryPressure, State: healthFactorAvailable,
			Deduction: healthDeduction(memPressureCritPenalty), Severity: "danger", Issue: "Critical Memory",
		}
	case "normal":
		pressureEntry.State = healthFactorAvailable
		pressureEntry.Severity = "ok"
		pressureEntry.Deduction = healthDeduction(0)
	}
	factors = append(factors, pressureEntry)

	// Disk penalty.
	diskPenalty := 0.0
	diskEntry := HealthFactorEntry{
		Kind: healthFactorDisk, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if len(disks) > 0 {
		diskUsage := disks[0].UsedPercent
		if diskUsage > diskWarnThreshold {
			if diskUsage > diskCritThreshold {
				diskPenalty = healthDiskWeight * (diskUsage - diskWarnThreshold) / (100 - diskWarnThreshold)
			} else {
				diskPenalty = (healthDiskWeight / 2) * (diskUsage - diskWarnThreshold) / (diskCritThreshold - diskWarnThreshold)
			}
		}
		score -= diskPenalty
		diskSeverity := "ok"
		diskIssue := ""
		if diskIsCritical(disks[0]) {
			diskSeverity = "danger"
			diskIssue = "Disk Almost Full"
			issues = append(issues, diskIssue)
		} else if diskUsage > diskWarnThreshold {
			diskSeverity = "warn"
		}
		diskEntry = HealthFactorEntry{
			Kind: healthFactorDisk, State: healthFactorAvailable,
			Deduction: healthDeduction(diskPenalty), Severity: diskSeverity, Issue: diskIssue,
		}
	}
	factors = append(factors, diskEntry)

	// Disk SMART hard cap.
	smartEntry := HealthFactorEntry{
		Kind: healthFactorDiskSmart, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	failingDisk := false
	smartKnown := len(disks) > 0
	for _, disk := range disks {
		if disk.SmartStatus == smartStatusFailing {
			failingDisk = true
			break
		}
		if disk.SmartStatus == smartStatusUnknown || disk.SmartStatus == smartStatusUnsupported {
			smartKnown = false
		}
	}
	if failingDisk {
		capApplied := score > 44
		if score > 44 {
			score = 44
		}
		caps = append(caps, HealthCapRecord{
			Kind: "smart_failing", Bound: 44, Applied: capApplied, Reason: "Disk SMART Failing",
		})
		issues = append(issues, "Disk SMART Failing")
		smartEntry = HealthFactorEntry{
			Kind: healthFactorDiskSmart, State: healthFactorAvailable,
			Deduction: healthDeduction(0), Severity: "danger", Issue: "Disk SMART Failing",
		}
	} else if smartKnown {
		smartEntry.State = healthFactorAvailable
		smartEntry.Severity = "ok"
		smartEntry.Deduction = healthDeduction(0)
	}
	factors = append(factors, smartEntry)

	// Thermal penalty.
	thermalPenalty := 0.0
	thermalEntry := HealthFactorEntry{
		Kind: healthFactorThermal, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if thermal.CPUTemp > 0 {
		thermalSeverity := "ok"
		if thermal.CPUTemp > thermalNormalThreshold {
			if thermal.CPUTemp > thermalHighThreshold {
				thermalPenalty = healthThermalWeight
				thermalSeverity = "danger"
				issues = append(issues, "Overheating")
			} else {
				thermalPenalty = healthThermalWeight * (thermal.CPUTemp - thermalNormalThreshold) / (thermalHighThreshold - thermalNormalThreshold)
				thermalSeverity = "warn"
			}
		}
		score -= thermalPenalty
		thermalIssue := ""
		if thermal.CPUTemp > thermalHighThreshold {
			thermalIssue = "Overheating"
		}
		thermalEntry = HealthFactorEntry{
			Kind: healthFactorThermal, State: healthFactorAvailable,
			Deduction: healthDeduction(thermalPenalty), Severity: thermalSeverity, Issue: thermalIssue,
		}
	}
	factors = append(factors, thermalEntry)

	// Disk IO penalty.
	ioPenalty := 0.0
	totalIO := diskIO.ReadRate + diskIO.WriteRate
	ioSeverity := "ok"
	if totalIO > ioNormalThreshold {
		if totalIO > ioHighThreshold {
			ioPenalty = healthIOWeight
			ioSeverity = "danger"
			issues = append(issues, "Heavy Disk IO")
		} else {
			ioPenalty = healthIOWeight * (totalIO - ioNormalThreshold) / (ioHighThreshold - ioNormalThreshold)
			ioSeverity = "warn"
		}
	}
	score -= ioPenalty
	ioIssue := ""
	if totalIO > ioHighThreshold {
		ioIssue = "Heavy Disk IO"
	}
	// 独立采集证据：读或写速率非零。探针失败、首个采样间隔与空闲机都回零
	// 速率，三者无可靠判据区分，零体归 unavailable。
	ioEntry := HealthFactorEntry{
		Kind: healthFactorDiskIO, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if diskIO.ReadRate > 0 || diskIO.WriteRate > 0 {
		ioEntry.State = healthFactorAvailable
		ioEntry.Deduction = healthDeduction(ioPenalty)
		ioEntry.Severity = ioSeverity
		ioEntry.Issue = ioIssue
	}
	factors = append(factors, ioEntry)

	// Battery health penalty. 空切片无法区分“本机无电池”与“探针失败/fast 未
	// 采集”，一律 unavailable，不冒充“无此硬件”。
	batteryEntry := HealthFactorEntry{
		Kind: healthFactorBattery, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if len(batteries) > 0 {
		batterySev := ""
		for _, b := range batteries {
			var sev string
			if batteryReportsService(b.Health) {
				sev = "danger"
			} else {
				_, sev = batteryHealthLabel(b.CycleCount, b.Capacity)
			}
			if sev == "danger" {
				batterySev = "danger"
				break
			}
			if sev == "warn" {
				batterySev = "warn"
			}
		}
		switch batterySev {
		case "danger":
			score -= 5
			issues = append(issues, "Battery Service Soon")
			batteryEntry = HealthFactorEntry{
				Kind: healthFactorBattery, State: healthFactorAvailable,
				Deduction: healthDeduction(5), Severity: "danger", Issue: "Battery Service Soon",
			}
		case "warn":
			score -= 2
			batteryEntry = HealthFactorEntry{
				Kind: healthFactorBattery, State: healthFactorAvailable,
				Deduction: healthDeduction(2), Severity: "warn",
			}
		default:
			// healthy 不扣分；unknown（容量/循环次数不可核验）不按健康展示，
			// 也不把零扣分写成“无扣分”：deduction 留 nil。
			label, _ := batteryHealthLabel(batteries[0].CycleCount, batteries[0].Capacity)
			severity := "ok"
			var deduction *float64 = healthDeduction(0)
			if label == "" {
				severity = "unknown"
				deduction = nil
			}
			batteryEntry = HealthFactorEntry{
				Kind: healthFactorBattery, State: healthFactorAvailable,
				Deduction: deduction, Severity: severity,
			}
		}
	}
	factors = append(factors, batteryEntry)

	// Uptime penalty (long uptime without restart).
	uptimeEntry := HealthFactorEntry{
		Kind: healthFactorUptime, State: healthFactorUnavailable,
		Deduction: nil, Severity: "unknown",
	}
	if uptimeSecs > 0 {
		uptimeSev := uptimeSeverity(uptimeSecs)
		uptimeDeduction := 0.0
		uptimeIssue := ""
		if uptimeSecs > uptimeDangerSecs {
			uptimeDeduction = 3
			uptimeIssue = "Restart Recommended"
			issues = append(issues, uptimeIssue)
		} else if uptimeSecs > uptimeWarnSecs {
			uptimeDeduction = 1
		}
		score -= uptimeDeduction
		uptimeEntry = HealthFactorEntry{
			Kind: healthFactorUptime, State: healthFactorAvailable,
			Deduction: healthDeduction(uptimeDeduction), Severity: uptimeSev, Issue: uptimeIssue,
		}
	}
	factors = append(factors, uptimeEntry)

	// Clamp score.
	floorApplied := false
	ceilingApplied := false
	if score < 0 {
		score = 0
		floorApplied = true
	}
	if score > 100 {
		score = 100
		ceilingApplied = true
	}
	if floorApplied {
		caps = append(caps, HealthCapRecord{Kind: "floor", Bound: 0, Applied: true})
	}
	if ceilingApplied {
		caps = append(caps, HealthCapRecord{Kind: "ceiling", Bound: 100, Applied: true})
	}

	// Build message (same bands and join order as the original score function).
	var msg string
	switch {
	case score >= scoreExcellentThreshold:
		msg = "Excellent"
	case score >= scoreGoodThreshold:
		msg = "Good"
	case score >= scoreFairThreshold:
		msg = "Fair"
	default:
		msg = "Needs Attention"
	}
	if len(issues) > 0 {
		msg = msg + ": " + strings.Join(issues, ", ")
	}

	return int(score), msg, HealthExplanation{
		Score:   int(score),
		Message: msg,
		Factors: factors,
		Caps:    caps,
	}
}
