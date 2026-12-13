import Foundation

/// Local, allow-listed text. This does not collect anything, run diagnostics, or
/// perform export. Never append the raw status snapshot or backend score message.
public enum DoctorPreview {
    public static func text(for snapshot: Snapshot) -> String {
        let report = DoctorReport(snapshot: snapshot)
        let score = report.score.map { "\($0)/100" }
        func bytes(_ value: DoctorReport.Usage?) -> String? { value.map { "\($0.used) / \($0.total) B" } }
        let memory = bytes(report.memoryBytes)
        let swap = bytes(report.swapBytes)
        let pressure: String? = switch report.memoryPressure {
        case .normal: "正常"
        case .warn: "偏高"
        case .critical: "严重"
        case nil: nil
        }
        let remaining = report.rootVolumeRemainingBytes.map { "\($0) B" }
        let findings = report.verifiedScoreFindings.map { "\($0) 项" }
        return [
            "只读诊断预览（未执行专项检查）",
            "后端评分：\(score ?? "未核验")",
            "内存占用：\(memory ?? "未核验")",
            "内存压力：\(pressure ?? "未核验")",
            "交换空间：\(swap ?? "未核验")",
            "根卷报告余量：\(remaining ?? "未核验")",
            "已核验评分提示：\(findings ?? "未核验")",
            "系统权限：未执行专项检查"
        ].joined(separator: "\n")
    }
}
