import Foundation

// F045 · CPU 分核估算标志与两级逻辑核心数的展示判据。
//
// 一致性检查在 `Snapshot.CPU` 解码时完成：P/E 两级都为正且合计等于逻辑总数才
// 成对保留。本模型只做状态分类，不再二次推断，也不按 `per_core` 数组位置把某个
// 读数归入 P 档或 E 档。Go 的 `core_count` 可能回退到运行时逻辑数，不能当作已核验
// 物理核心展示；本证据不输出物理核心数。快照不含 GPU 与频率字段，这里也不补。

public struct CpuCoreEvidence: Sendable, Equatable {
    /// 分核估算标志的三种口径。`false` 仅表示未走填充分支，不证明逐核读数已核验；
    /// 旧快照缺字段、`null` 或类型异常都归为 `unknown`。
    public enum Estimate: Sendable, Equatable {
        /// `per_core_estimated == true`：分核读数来自填充回退数组。
        case estimated
        /// `per_core_estimated == false`：未走填充分支；标志本身不是核验结论。
        case sampled
        /// 缺字段 / `null` / 类型异常：未知。
        case unknown
    }

    /// 快照是否携带 CPU 段；缺整段时视图不留任何证据行。
    public let present: Bool
    public let estimate: Estimate
    /// P/E 两级逻辑核心数；仅当两级合计与逻辑总数一致时成对保留，否则同时为 nil。
    public let pCores: Int?
    public let eCores: Int?
    /// 1/5/15 分钟负载均值；整段缺失或三项均无读数时为 nil。
    public let load1: Double?
    public let load5: Double?
    public let load15: Double?

    public init(cpu: Snapshot.CPU?) {
        guard let cpu else {
            present = false
            estimate = .unknown
            pCores = nil
            eCores = nil
            load1 = nil
            load5 = nil
            load15 = nil
            return
        }
        present = true
        switch cpu.per_core_estimated {
        case true: estimate = .estimated
        case false: estimate = .sampled
        case nil: estimate = .unknown
        }
        pCores = cpu.p_core_count
        eCores = cpu.e_core_count
        load1 = cpu.load1
        load5 = cpu.load5
        load15 = cpu.load15
    }

    /// 成对保留的 P/E 档；任一档缺失（解码层已判定合计不一致）时为 nil。
    public struct Tiers: Sendable, Equatable {
        public let p, e: Int

        public init(p: Int, e: Int) {
            self.p = p
            self.e = e
        }
    }

    public var coreTiers: Tiers? {
        guard let p = pCores, let e = eCores else { return nil }
        return Tiers(p: p, e: e)
    }

    /// 是否存在可展示的证据；快照整段缺失时视图留空，不生成占位文案。
    public var hasEvidence: Bool { present }

    /// 负载 1/5/15 行；三项均无读数时为 nil，不补 0 或「空闲」。
    public var loadText: String? {
        guard present, load1 != nil || load5 != nil || load15 != nil else { return nil }
        func value(_ load: Double?) -> String {
            guard let load else { return "—" }
            return load.formatted(.number.precision(.fractionLength(0...1)))
        }
        return "负载 1/5/15：\(value(load1)) · \(value(load5)) · \(value(load15))"
    }

    /// 供视图分行展示的证据行，顺序固定：估算标志 → P/E 两级逻辑核心 → 负载均值。
    /// 行内不出现物理核心数、GPU、频率，也不把逐核读数贴到某个核心档位。
    public var lines: [String] {
        guard present else { return [] }
        var rows: [String] = []
        switch estimate {
        case .estimated: rows.append("分核：估算填充")
        case .sampled: rows.append("分核：未走填充")
        case .unknown: rows.append("分核：未核验")
        }
        if let tiers = coreTiers {
            rows.append("\(tiers.p) P 逻辑核心 · \(tiers.e) E 逻辑核心")
        }
        if let loadText { rows.append(loadText) }
        return rows
    }
}
