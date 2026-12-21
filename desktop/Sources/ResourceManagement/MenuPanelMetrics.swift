import Foundation
import ResourceCore

/// F188 · 菜单栏状态面板真实指标。
struct MenuPanelMetrics: Equatable {
    let gpuName: String?
    let gpuUsagePercent: Double?
    let networkInterfaces: [NetworkDetail.Interface]
    let fanRPM: Int?
    let batteryPercent: Double?
    let batteryCycles: Int?
    let batteryStatus: String?
    let processRows: [ProcessRanking.Row]

    init(snapshot: Snapshot?) {
        let gpu = snapshot?.gpu?.first
        gpuName = gpu?.name
        gpuUsagePercent = gpu?.usagePercent
        networkInterfaces = snapshot?.networkDetail.interfaces ?? []
        fanRPM = snapshot?.thermalEvidence.reportedFanRPM
        let battery = snapshot?.batteryEvidence.batteries?.first
        batteryPercent = battery?.percent
        batteryCycles = battery?.cycleCount
        batteryStatus = battery?.status
        processRows = Array((snapshot?.processRanking.rows ?? []).prefix(3))
    }
}
