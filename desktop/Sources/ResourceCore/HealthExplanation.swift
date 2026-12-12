import Foundation

// F044 · 健康分扣分明细的解码契约与展示模型。
//
// 只消费 CLI 快照既有的 `health_score` / `health_score_msg` 与可选的
// `health_explanation` 对象；扣分、硬上限、因素可用性一律以 Go 侧解释为准。
// Swift 不重算阈值，也不从缺字段推断异常或正常：旧快照、快快照没有携带
// explanation 时，明细状态为 unavailable，只展示既有分值与文案。

/// CLI 快照中与健康分相关的最小解码契约。字段全部可选，缺字段不解零、不臆测。
public struct HealthSnapshot: Decodable, Sendable, Equatable {
    public let health_score: Int?
    public let health_score_msg: String?
    public let health_explanation: HealthExplanation?
}

/// Go 侧 `HealthExplanation` 的同构解码结构。
public struct HealthExplanation: Decodable, Sendable, Equatable {
    public struct Factor: Decodable, Sendable, Equatable {
        public let kind: String
        public let state: String
        public let deduction: Double?
        public let severity: String
        public let issue: String?
    }

    public struct Cap: Decodable, Sendable, Equatable {
        public let kind: String
        public let bound: Int
        public let applied: Bool
        public let reason: String?
    }

    public let score: Int?
    public let message: String?
    public let factors: [Factor]?
    public let caps: [Cap]?
}

/// 因素可用性；未知字符串归为 unknown，不折叠成 available 或 ok。
public enum HealthFactorState: String, Sendable, Equatable {
    case available
    case unavailable
    case absent
    case unknown
}

public struct HealthFactorRow: Sendable, Equatable, Identifiable {
    public var id: String { kind }
    public let kind: String
    public let state: HealthFactorState
    public let deduction: Double?
    public let severity: String
    public let issue: String?

    public init(
        kind: String,
        state: HealthFactorState,
        deduction: Double?,
        severity: String,
        issue: String?
    ) {
        self.kind = kind
        self.state = state
        self.deduction = deduction
        self.severity = severity
        self.issue = issue
    }
}

public struct HealthCapRow: Sendable, Equatable, Identifiable {
    public var id: String { kind }
    public let kind: String
    public let bound: Int
    public let applied: Bool
    public let reason: String?

    public init(kind: String, bound: Int, applied: Bool, reason: String?) {
        self.kind = kind
        self.bound = bound
        self.applied = applied
        self.reason = reason
    }
}

/// 明细是否随快照返回。
public enum HealthBreakdownState: Sendable, Equatable {
    /// 快照携带了 Go 侧解释，按因素与上限渲染。
    case ready
    /// 旧 schema / 快快照未携带解释；不补算、不推断。
    case unavailable
}

/// 视图直接消费的展示模型。
public struct HealthBreakdown: Sendable, Equatable {
    public let score: Int?
    public let message: String?
    public let state: HealthBreakdownState
    public let factors: [HealthFactorRow]
    public let caps: [HealthCapRow]

    public init(
        score: Int?,
        message: String?,
        state: HealthBreakdownState,
        factors: [HealthFactorRow],
        caps: [HealthCapRow]
    ) {
        self.score = score
        self.message = message
        self.state = state
        self.factors = factors
        self.caps = caps
    }
}

/// 因素机器键到展示标签的纯映射。键来自 Go 侧，文案只在桌面端这一层翻译；
/// 未知键回退到原键，不臆测因素含义。
public enum HealthLabels {
    public static func factorKind(_ kind: String) -> String {
        switch kind {
        case "cpu": return "CPU 占用"
        case "memory": return "内存占用"
        case "memory_pressure": return "内存压力"
        case "disk": return "磁盘空间"
        case "disk_smart": return "磁盘 SMART"
        case "thermal": return "CPU 温度"
        case "disk_io": return "磁盘读写"
        case "battery": return "电池"
        case "uptime": return "运行时长"
        default: return kind
        }
    }

    public static func state(_ state: HealthFactorState) -> String {
        switch state {
        case .available: return "实测"
        case .unavailable: return "未核验"
        case .absent: return "无此硬件"
        case .unknown: return "未知"
        }
    }
}

public enum HealthExplainer {
    /// 从快照解码结果构建展示模型。解释对象缺失时明细为 unavailable，
    /// 既有 `health_score` / `health_score_msg` 原样透传。
    public static func breakdown(_ snapshot: HealthSnapshot) -> HealthBreakdown {
        guard let explanation = snapshot.health_explanation else {
            return HealthBreakdown(
                score: snapshot.health_score,
                message: snapshot.health_score_msg,
                state: .unavailable,
                factors: [],
                caps: []
            )
        }

        // 同一因素键在生产者侧只出现一次；重复键保留首条，避免 Identifiable 行撞 id。
        var seenKinds = Set<String>()
        let factors = (explanation.factors ?? []).compactMap { factor -> HealthFactorRow? in
            guard seenKinds.insert(factor.kind).inserted else { return nil }
            return HealthFactorRow(
                kind: factor.kind,
                state: HealthFactorState(rawValue: factor.state) ?? .unknown,
                deduction: Self.validDeduction(factor.deduction),
                severity: factor.severity,
                issue: Self.cleanIssue(factor.issue)
            )
        }
        // 生产者上限只取 0 / 44 / 100；越界 bound 不进明细行。
        let caps = (explanation.caps ?? []).compactMap { cap -> HealthCapRow? in
            guard (0...100).contains(cap.bound) else { return nil }
            return HealthCapRow(kind: cap.kind, bound: cap.bound, applied: cap.applied, reason: cap.reason)
        }

        return HealthBreakdown(
            score: explanation.score ?? snapshot.health_score,
            message: explanation.message ?? snapshot.health_score_msg,
            state: .ready,
            factors: factors,
            caps: caps
        )
    }

    /// 扣分只采信有限且非负的值。Go 罚分恒 ≥ 0；NaN / Infinity / 负值只可能来自
    /// 坏快照或异常传输，置 nil，不补零、不重算。
    private static func validDeduction(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// 问题文案裁剪首尾空白；含控制字符或换行的片段不进入明细，与进程名、
    /// 配件名的既有过滤口径一致。
    private static func cleanIssue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        guard raw.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
