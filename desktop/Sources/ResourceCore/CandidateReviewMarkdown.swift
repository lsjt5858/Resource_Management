public extension CandidateReview {
    /// Exports review data from the current selection without authorizing a file operation.
    func markdownForSelectedItems() -> String? {
        let entries = selectedItems.compactMap { item -> String? in
            let risk = risk(for: item)
            guard risk != .protected else { return nil }

            let markers = item.matchedMarkers.map(Self.markdownField).joined(separator: ", ")
            return """
                路径：\(Self.markdownField(item.url.path))
                类别：\(Self.markdownField(item.category.rawValue))
                审查风险：\(Self.markdownField(risk.rawValue))
                估算占用：\(item.measuredBytes) 字节
                识别规则：\(Self.markdownField(item.reason))
                命中的项目标记：[\(markers)]
                进程占用：\(Self.markdownField(item.evidence.openHandles.description))
                Git 跟踪：\(Self.markdownField(item.evidence.gitTracking.description))
                """
        }
        guard !entries.isEmpty else { return nil }

        let scanStatus = report.complete ? "complete（完整）" : "partial（不完整）"
        return """
            # 已选审查清单

            仅供审查，不是删除授权。估算占用不代表可释放空间。

            ```
            扫描状态：\(scanStatus)

            \(entries.joined(separator: "\n\n"))
            ```
            """
    }

    // Quote each field; escape quotes and backslashes so \u{HEX} denotes only an encoded scalar.
    private static func markdownField(_ value: String) -> String {
        var field = "\""
        for scalar in value.unicodeScalars {
            switch (scalar, scalar.properties.generalCategory) {
            case ("\"", _), ("\\", _):
                field += "\\"
                field.unicodeScalars.append(scalar)
            case ("`", _), (_, .control), (_, .format), (_, .lineSeparator), (_, .paragraphSeparator):
                field += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default:
                field.unicodeScalars.append(scalar)
            }
        }
        return field + "\""
    }
}
