import Foundation
import ResourceCore
import SystemConfiguration

/// 状态卡片右上角的信息徽标：一个简短摘要，加上点击/悬停可见的详细读数。
struct StatusCardInfo: Equatable {
    struct Row: Equatable {
        let label: String
        let value: String
    }

    let badge: String
    let title: String
    let rows: [Row]
    var note: String? = nil

    var helpText: String {
        ([title] + rows.map { "\($0.label)：\($0.value)" } + (note.map { [$0] } ?? []))
            .joined(separator: "\n")
    }
}

/// 只读网络接口类型名称。阻止在预览/离屏夹具中查询宿主接口表。
enum NetworkInterfaceDisplay {
    static func localizedType(forBSDName name: String, preview: Bool) -> String? {
        guard !preview else { return nil }
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return nil }
        for interface in interfaces {
            guard (SCNetworkInterfaceGetBSDName(interface) as String?) == name else { continue }
            let localized = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?)
            let type = (SCNetworkInterfaceGetInterfaceType(interface) as String?) ?? ""
            return classify(localized: localized, type: type, bsdName: name)
        }
        return nil
    }

    static func classify(localized: String?, type: String, bsdName: String) -> String? {
        if type == "IEEE80211" || localized?.localizedCaseInsensitiveContains("wi-fi") == true {
            return "Wi-Fi"
        }
        if type == "Ethernet" { return "以太网" }
        if type == "Bridge" { return localized?.isEmpty == false ? localized : "网桥" }
        if let localized, !localized.trimmingCharacters(in: .whitespaces).isEmpty { return localized }
        return bsdName.isEmpty ? nil : bsdName
    }
}

enum StatusCardInfoBuilder {
    // MARK: - 健康度 / 硬件

    static func hardware(_ snapshot: Snapshot?) -> StatusCardInfo {
        let hardware = snapshot?.hardwareEvidence
        let row = hardware?.hardware
        let chip = row?.chipName
        let shortChip = shortChipName(chip)
        var rows: [StatusCardInfo.Row] = [
            .init(label: "芯片", value: chip ?? "未采集")
        ]
        let cpu = snapshot?.cpu
        if let logical = cpu?.logical_cpu, logical > 0 {
            if let p = cpu?.p_core_count, let e = cpu?.e_core_count {
                rows.append(.init(label: "CPU 核心数", value: "\(logical)（\(p) 性能 + \(e) 能效）"))
            } else {
                rows.append(.init(label: "CPU 核心数", value: "\(logical) 个逻辑核心"))
            }
        } else {
            rows.append(.init(label: "CPU 核心数", value: "未采集"))
        }
        let gpuCores = snapshot?.gpu?.first?.coreCount
        rows.append(.init(label: "GPU 核心数", value: gpuCores.map { "\($0) 核" } ?? "未采集"))
        rows.append(.init(label: "内存", value: row?.totalRAM ?? "未采集"))
        rows.append(.init(label: "macOS", value: row?.osVersion ?? "未采集"))
        rows.append(.init(label: "机型", value: row?.model ?? "未采集"))
        rows.append(.init(label: "已开机", value: uptimeText(hardware)))
        return StatusCardInfo(badge: shortChip ?? "硬件信息", title: "硬件信息", rows: rows,
                              note: "来自本次状态快照，不重新查询硬件。")
    }

    private static func shortChipName(_ chip: String?) -> String? {
        guard let chip else { return nil }
        let trimmed = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("apple ") {
            return String(trimmed.dropFirst("apple ".count))
        }
        return trimmed
    }

    private static func uptimeText(_ evidence: HardwareEvidence?) -> String {
        if let uptime = evidence?.uptime, !uptime.isEmpty { return uptime }
        guard let seconds = evidence?.uptimeSeconds else { return "未采集" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天" }
        if hours > 0 { return minutes > 0 ? "\(hours) 小时 \(minutes) 分" : "\(hours) 小时" }
        return minutes > 0 ? "\(minutes) 分钟" : "不足 1 分钟"
    }

    // MARK: - CPU

    static func cpu(_ snapshot: Snapshot?) -> StatusCardInfo {
        let cpu = snapshot?.cpu
        let temperature = snapshot?.thermalEvidence.cpuTempCelsius
        var rows: [StatusCardInfo.Row] = [
            .init(label: "使用率", value: DashboardFormat.percent(cpu?.usage)),
            .init(label: "逻辑核心", value: cpu?.logical_cpu.map { "\($0) 个" } ?? "未采集")
        ]
        if let p = cpu?.p_core_count, let e = cpu?.e_core_count {
            rows.append(.init(label: "核心分组", value: "\(p) 性能 · \(e) 能效"))
        } else {
            rows.append(.init(label: "核心分组", value: "未采集"))
        }
        let evidence = CpuCoreEvidence(cpu: cpu)
        if let load = evidence.loadText {
            rows.append(.init(label: "负载", value: load))
        } else {
            rows.append(.init(label: "负载", value: "未采集"))
        }
        switch evidence.estimate {
        case .estimated: rows.append(.init(label: "分核采样", value: "估算填充"))
        case .sampled: rows.append(.init(label: "分核采样", value: "未走填充"))
        case .unknown: rows.append(.init(label: "分核采样", value: "未核验"))
        }
        rows.append(.init(label: "温度", value: temperatureText(temperature) ?? "未采集"))
        return StatusCardInfo(badge: temperatureText(temperature) ?? "温度未采集", title: "CPU 详情", rows: rows)
    }

    static func temperatureText(_ value: Double?) -> String? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return "\(Int(value.rounded()))°C"
    }

    // MARK: - GPU

    static func gpu(_ snapshot: Snapshot?) -> StatusCardInfo {
        let row = snapshot?.gpu?.first
        let temperature = snapshot?.thermalEvidence.gpuTempCelsius
        var rows: [StatusCardInfo.Row] = [
            .init(label: "型号", value: row?.name ?? "未采集"),
            .init(label: "使用率", value: row?.usagePercent.map { DashboardFormat.percent($0) } ?? "未采集"),
            .init(label: "核心数", value: row?.coreCount.map { "\($0) 核" } ?? "未采集")
        ]
        if let memory = row?.memoryUsed {
            rows.append(.init(label: "在役内存", value: "\(memory.formatted(.number.precision(.fractionLength(0...1)))) MiB"))
        } else {
            rows.append(.init(label: "在役内存", value: "未采集"))
        }
        rows.append(.init(label: "温度", value: temperatureText(temperature) ?? "未采集"))
        return StatusCardInfo(badge: temperatureText(temperature) ?? "温度未采集", title: "GPU 详情", rows: rows)
    }

    // MARK: - 内存

    static func memory(_ snapshot: Snapshot?) -> StatusCardInfo {
        let memory = snapshot?.memory
        let pressure = MemoryPressureSummary(memory: memory)
        var rows: [StatusCardInfo.Row] = [
            .init(label: "使用率", value: DashboardFormat.percent(memory?.used_percent))
        ]
        if let used = memory?.used, let total = memory?.total {
            rows.append(.init(label: "已用 / 总量", value: "\(DashboardFormat.bytes(used)) / \(DashboardFormat.bytes(total))"))
        } else {
            rows.append(.init(label: "已用 / 总量", value: "未采集"))
        }
        rows.append(.init(label: "交换", value: MemorySwapSummary(memory: memory).text))
        rows.append(.init(label: "压缩", value: MemoryCompressionSummary(memory: memory).text))
        rows.append(.init(label: "有线内存", value: memory?.wired_bytes.map(DashboardFormat.bytes) ?? "未核实"))
        rows.append(.init(label: "应用内存估算", value: memory?.app_estimate_bytes.map(DashboardFormat.bytes) ?? "未核实"))
        rows.append(.init(label: "内存压力", value: pressure.text))
        return StatusCardInfo(badge: pressureBadge(pressure), title: "内存详情", rows: rows)
    }

    private static func pressureBadge(_ pressure: MemoryPressureSummary) -> String {
        switch pressure {
        case .normal: "压力正常"
        case .warn: "压力偏高"
        case .critical: "压力紧急"
        case .unknown: "压力未核验"
        }
    }

    // MARK: - 电池

    static func battery(_ snapshot: Snapshot?) -> StatusCardInfo {
        let evidence = snapshot?.batteryEvidence
        let row = evidence?.batteries?.first
        let healthBadge = row?.capacity.map { "健康 \($0)%" } ?? "健康未采集"
        var rows: [StatusCardInfo.Row] = []
        if evidence?.listState == .empty {
            rows.append(.init(label: "状态", value: "未发现已记录的电池"))
        } else if evidence?.listState == .unavailable || evidence?.listState == .allDropped {
            rows.append(.init(label: "状态", value: "电池读数不可用"))
        }
        if let row {
            rows.append(.init(label: "电量", value: row.percent.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))%" } ?? "未采集"))
            if let status = row.status { rows.append(.init(label: "状态", value: status)) }
            rows.append(.init(label: "健康", value: row.health ?? "未采集"))
            rows.append(.init(label: "最大容量", value: row.capacity.map { "\($0)%" } ?? "未采集"))
            rows.append(.init(label: "循环次数", value: row.cycleCount.map { "\($0) 次" } ?? "未采集"))
            if let timeLeft = row.timeLeft { rows.append(.init(label: "剩余时间", value: timeLeft)) }
        }
        let power = evidence?.power
        rows.append(.init(label: "电池温度", value: power?.batteryTempCelsius.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) °C" } ?? "未采集"))
        rows.append(.init(label: "整机功耗", value: power?.systemPowerWatts.map(watts) ?? "未采集"))
        rows.append(.init(label: "适配器", value: power?.adapterPowerWatts.map(watts) ?? "未采集"))
        rows.append(.init(label: "电池功率", value: power?.batteryPowerWatts.map(watts) ?? "未采集"))
        rows.append(.init(label: "功率方向", value: BatteryEvidenceLabels.direction(power?.direction)))
        if rows.isEmpty { rows.append(.init(label: "状态", value: "未取得电池读数")) }
        return StatusCardInfo(badge: healthBadge, title: "电池详情", rows: rows)
    }

    private static func watts(_ value: Double) -> String {
        "\(abs(value).formatted(.number.precision(.fractionLength(0...1)))) W"
    }

    // MARK: - 可用空间

    static func disk(_ snapshot: Snapshot?) -> StatusCardInfo {
        let disks = snapshot?.disks ?? []
        let root = disks.first(where: { $0.mount == "/" }) ?? disks.first
        var rows: [StatusCardInfo.Row] = []
        guard let root else {
            rows.append(.init(label: "状态", value: "未采集卷数据"))
            return StatusCardInfo(badge: "未采集", title: "磁盘详情", rows: rows)
        }
        rows.append(.init(label: "挂载点", value: root.mount))
        rows.append(.init(label: "设备", value: root.device))
        if let fstype = root.fstype { rows.append(.init(label: "文件系统", value: fstype)) }
        if let external = root.external {
            rows.append(.init(label: "类型", value: external ? "外置" : "内置"))
        }
        rows.append(.init(label: "总容量", value: DashboardFormat.bytes(root.total)))
        rows.append(.init(label: "已用", value: "\(DashboardFormat.bytes(root.used)) · \(DashboardFormat.percent(root.used_percent))"))
        rows.append(.init(label: "可用", value: root.available.map(DashboardFormat.bytes) ?? "未采集"))
        rows.append(.init(label: "空闲", value: root.free.map(DashboardFormat.bytes) ?? "未采集"))
        rows.append(.init(label: "可清除", value: root.purgeable.map(DashboardFormat.bytes) ?? "未采集"))
        rows.append(.init(label: "SMART", value: root.smartStatus ?? "未采集"))
        let rates = DiskIORates(diskIO: snapshot?.diskIO)
        rows.append(.init(label: "读写速率", value: rates.hasReading ? "读取 \(rates.readText) · 写入 \(rates.writeText)" : "未取得有效读数"))
        return StatusCardInfo(badge: DashboardFormat.bytes(root.total), title: "磁盘详情", rows: rows)
    }

    // MARK: - 网络

    static func network(_ snapshot: Snapshot?, interfaceLabel: (String) -> String?) -> StatusCardInfo {
        let detail = snapshot?.networkDetail
        let rows = detail?.interfaces ?? []
        let labels = rows.map { interfaceLabel($0.name) ?? $0.name }
        let uniqueLabels = labels.reduce(into: [String]()) { result, label in
            if !result.contains(label) { result.append(label) }
        }
        let badge = uniqueLabels.isEmpty ? "未采集" : uniqueLabels.joined(separator: " / ")
        var infoRows: [StatusCardInfo.Row] = []
        if rows.isEmpty {
            infoRows.append(.init(label: "接口", value: detail?.interfaceListState == .empty ? "快照未列出接口" : "未采集"))
        } else {
            for (index, row) in rows.enumerated() {
                let rate = "下载 \(NetworkAggregateRates.rateText(row.rxRateMBs, locale: Locale(identifier: "zh_CN"))) · 上传 \(NetworkAggregateRates.rateText(row.txRateMBs, locale: Locale(identifier: "zh_CN")))"
                infoRows.append(.init(label: "接口 \(row.name)", value: "\(labels[index]) · \(rate)"))
            }
        }
        if let history = detail?.history {
            infoRows.append(.init(label: "快照历史", value: "\(history.rx.count) 个采样"))
        } else {
            infoRows.append(.init(label: "快照历史", value: "未采集"))
        }
        return StatusCardInfo(badge: badge, title: "网络详情", rows: infoRows,
                              note: "只列快照接口与速率，不推断默认路由或活动接口。")
    }

    // MARK: - 风扇

    static func fan(_ fans: [PhysicalFan]) -> StatusCardInfo {
        let readings = fans.compactMap { fan -> Double? in
            guard let rpm = fan.measuredRPM, rpm > 0, fan.maximum > 0 else { return nil }
            return min(100, max(0, Double(rpm) / Double(fan.maximum) * 100))
        }
        let badge: String
        if readings.isEmpty {
            badge = "未采集"
        } else {
            let average = readings.reduce(0, +) / Double(readings.count)
            badge = "转速 \(Int(average.rounded()))%"
        }
        var rows: [StatusCardInfo.Row] = []
        if fans.isEmpty {
            rows.append(.init(label: "状态", value: "尚未读取到风扇读数"))
        } else {
            for fan in fans {
                let rpm = fan.measuredRPM.map { "\($0) RPM" } ?? "未采集"
                let percent = fan.measuredRPM.flatMap { rpm -> String? in
                    guard rpm > 0, fan.maximum > 0 else { return nil }
                    return "\(Int((min(100, max(0, Double(rpm) / Double(fan.maximum) * 100))).rounded()))%"
                } ?? "未采集"
                rows.append(.init(label: "风扇 \(fan.id + 1)",
                                  value: "\(rpm) · \(percent) · \(fanModeTitle(fan.controlMode)) · 上限 \(fan.maximum) RPM"))
            }
        }
        return StatusCardInfo(badge: badge, title: "风扇详情", rows: rows)
    }

    private static func fanModeTitle(_ mode: PhysicalFan.ControlMode) -> String {
        switch mode {
        case .auto: "自动"
        case .manual: "手动"
        case .system: "系统接管"
        case .unknown: "未知"
        }
    }
}
