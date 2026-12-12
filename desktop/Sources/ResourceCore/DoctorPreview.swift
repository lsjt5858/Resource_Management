import Foundation

/// Local, allow-listed text. This does not collect anything, run diagnostics, or
/// perform export. Never append the raw status snapshot or backend score message.
public enum DoctorPreview {
    public static func text(for snapshot: Snapshot) -> String {
        let score = snapshot.health_score.flatMap(Int.init(exactly:)).flatMap {
            (0...100).contains($0) ? "\($0)/100" : nil
        }
        let memory = snapshot.memory.flatMap { memory -> String? in
            guard let total = memory.total, total > 0, let used = memory.used, used <= total else { return nil }
            return "\(used) / \(total) B"
        }
        let swap = snapshot.memory.flatMap { memory -> String? in
            guard memory.swap_available == true, let total = memory.swap_total,
                  let used = memory.swap_used, used <= total else { return nil }
            return "\(used) / \(total) B"
        }
        return [
            "只读诊断预览（未执行专项检查）",
            "后端评分：\(score ?? "未核验")",
            "内存占用：\(memory ?? "未核验")",
            "交换空间：\(swap ?? "未核验")"
        ].joined(separator: "\n")
    }
}
