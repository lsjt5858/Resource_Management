package main

import (
	"fmt"
	"strings"
)

// Health score weights and thresholds.
const (
	// Weights.
	healthCPUWeight     = 30.0
	healthMemWeight     = 25.0
	healthDiskWeight    = 20.0
	healthThermalWeight = 15.0
	healthIOWeight      = 10.0

	// CPU.
	cpuNormalThreshold = 50.0
	cpuHighThreshold   = 85.0

	// Memory.
	memNormalThreshold     = 70.0
	memHighThreshold       = 88.0
	memPressureWarnPenalty = 5.0
	memPressureCritPenalty = 15.0

	// Disk. The two percentages shape the score penalty; whether a disk is
	// critical also needs free space, see diskIsCritical.
	diskWarnThreshold = 80.0
	diskCritThreshold = 93.0
	// A disk is critical at 90% used with under 30 GB free, roughly a macOS
	// update plus swap: a 2 TB disk at 90% still has 200 GB free. Mole Mac and
	// Mole for Windows use the same rule.
	diskCriticalPercent   = 90.0
	diskCriticalFreeBytes = 30_000_000_000

	// Thermal.
	thermalNormalThreshold = 65.0
	thermalHighThreshold   = 85.0

	// Disk IO (MB/s).
	ioNormalThreshold = 50.0
	ioHighThreshold   = 150.0

	// Battery.
	// Apple rates current MacBook batteries for 1000 full cycles at 80%
	// capacity; wear before that shows up through capacity, not the count.
	batteryCycleWarn = 1000
	batteryCapWarn   = 80
	batteryCapDanger = 60

	// Uptime (seconds).
	uptimeWarnDays   = 7
	uptimeDangerDays = 14
	uptimeWarnSecs   = uptimeWarnDays * 86400
	uptimeDangerSecs = uptimeDangerDays * 86400

	// Score display bands (shared with view.go score styling).
	scoreExcellentThreshold = 85
	scoreGoodThreshold      = 65
	scoreFairThreshold      = 45
)

// calculateHealthScore 是既有对外入口；评分主体在
// calculateHealthScoreWithExplanation（metrics_health_explain.go）。本 wrapper
// 保持原有分值、文案与语义不变，供既有调用与测试使用。
func calculateHealthScore(cpu CPUStatus, mem MemoryStatus, disks []DiskStatus, diskIO DiskIOStatus, thermal ThermalStatus, batteries []BatteryStatus, uptimeSecs uint64) (int, string) {
	score, msg, _ := calculateHealthScoreWithExplanation(cpu, mem, disks, diskIO, thermal, batteries, uptimeSecs)
	return score, msg
}

// diskIsCritical reports a disk at least 90% used with under 30 GB free.
func diskIsCritical(disk DiskStatus) bool {
	if disk.UsedPercent < diskCriticalPercent {
		return false
	}
	free := uint64(0)
	if disk.Total > disk.Used {
		free = disk.Total - disk.Used
	}
	return free < diskCriticalFreeBytes
}

// batteryReportsService reports whether the condition macOS gives for the
// battery asks for service: the IOKit condition values
// ("Check Battery", "Permanent Battery Failure" in IOPSKeys.h) and the
// wording macOS shows users ("Service Recommended", "Replace Soon", ...).
func batteryReportsService(health string) bool {
	switch strings.ToLower(strings.TrimSpace(health)) {
	case "check battery", "permanent battery failure", "service recommended",
		"service battery", "replace soon", "replace now":
		return true
	}
	return false
}

// batteryHealthLabel returns a human-readable health label and severity based on cycle count and capacity.
// Severity is "ok", "warn", "danger", or "unknown" (no label).
func batteryHealthLabel(cycles int, capacity int) (string, string) {
	if capacity > 0 && capacity < batteryCapDanger {
		return "Service Soon", "danger"
	}
	if cycles > batteryCycleWarn || (capacity > 0 && capacity < batteryCapWarn) {
		return "Fair", "warn"
	}
	if capacity <= 0 {
		return "", "unknown"
	}
	return "Healthy", "ok"
}

// uptimeSeverity returns "ok", "warn", or "danger" based on uptime seconds.
func uptimeSeverity(secs uint64) string {
	if secs > uptimeDangerSecs {
		return "danger"
	}
	if secs > uptimeWarnSecs {
		return "warn"
	}
	return "ok"
}

func formatUptime(secs uint64) string {
	days := secs / 86400
	hours := (secs % 86400) / 3600
	mins := (secs % 3600) / 60
	if days > 0 {
		// Only show days and hours when uptime is over 1 day (skip minutes for brevity)
		return fmt.Sprintf("%dd %dh", days, hours)
	}
	if hours > 0 {
		return fmt.Sprintf("%dh %dm", hours, mins)
	}
	return fmt.Sprintf("%dm", mins)
}
