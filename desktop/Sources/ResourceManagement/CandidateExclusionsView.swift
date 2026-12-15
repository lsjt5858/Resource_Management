import ResourceCore
import SwiftUI

struct CandidateExclusionsView: View {
    @ObservedObject var preferences: CandidateExclusionPreferences
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    func close() {
        if let onClose { onClose() } else { dismiss() }
    }
    @State private var path = ""
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("排除规则").font(.title2)
            Text("规则适用于所有项目。路径按字面匹配：排除候选本身、其祖先目录，或候选内部的任意子路径时，该候选整项排除；预设路径即使不存在也按规则保守排除，同级不同目录不受影响。撤销后，刷新可重新查找候选项。")
                .font(.callout).foregroundStyle(.secondary)
            if let rules = preferences.rules {
                Form {
                    Section("路径") {
                        HStack {
                            TextField("绝对路径", text: $path, prompt: Text("/Users/…/项目/node_modules"))
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(addPath)
                            Button("添加路径", action: addPath).disabled(path.isEmpty)
                        }
                        if rules.paths.isEmpty {
                            Text("没有路径规则").foregroundStyle(.secondary)
                        }
                        ForEach(rules.paths, id: \.self) { entry in
                            HStack {
                                Text(entry).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                                Spacer()
                                Button("撤销") { revokePath(entry) }
                                    .accessibilityLabel("撤销路径规则：\(entry)")
                            }
                        }
                    }
                    Section("类别") {
                        ForEach(CandidateScan.Category.allCases, id: \.self) { category in
                            Toggle("排除\(category.rawValue)", isOn: Binding(
                                get: { preferences.rules?.categories.contains(category) == true },
                                set: { excluded in setCategory(category, excluded: excluded) }
                            ))
                        }
                    }
                }.formStyle(.grouped)
                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
            } else {
                Label(CandidateExclusionPreferences.SaveError.unavailable.localizedDescription,
                      systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("关闭", action: close).keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(minWidth: 500, minHeight: 350)
    }

    private func addPath() {
        if addManualPath(path) { path = "" }
    }

    @discardableResult
    func addManualPath(_ input: String) -> Bool {
        edit { try $0.addPath(input) }
    }

    func revokePath(_ input: String) {
        edit { $0.removePath(input) }
    }

    func setCategory(_ category: CandidateScan.Category, excluded: Bool) {
        edit { $0.setCategory(category, excluded: excluded) }
    }

    @discardableResult
    private func edit(_ change: (inout CandidateExclusions) throws -> Void) -> Bool {
        do {
            try preferences.update(change)
            issue = nil
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
}
