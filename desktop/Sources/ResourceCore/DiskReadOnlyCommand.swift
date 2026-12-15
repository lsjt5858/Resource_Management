import Foundation

/// F040 · 为已通过页面层复核的本地目录生成只读分析命令文本。
///
/// 本类型只拼装字符串：不执行命令、不访问剪贴板、不打开访达。命令目标的
/// 存在性与“仍在本次扫描范围内”由页面层复用 `DiskReport.revealURL(for:)`
/// 重新核验后再调用本类型；这里只做路径拼写安全校验与 shell 引用。
public enum DiskReadOnlyCommand {
    /// 生成 `mo analyze '<path>'`。路径必须是本地绝对拼写；拒绝相对路径、
    /// NUL 字节与 `..` 穿越分量。输入不合法时返回 nil，不生成半成品命令。
    public static func analyzeCommand(for path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let components = path.utf8.split(separator: 47)
        guard !components.contains(where: { $0.elementsEqual([46, 46]) }) else { return nil }
        return "mo analyze \(shellQuoted(path))"
    }

    /// Shell 单引号引用：包一层单引号，内部单引号以 `'\''` 断开重接。
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
