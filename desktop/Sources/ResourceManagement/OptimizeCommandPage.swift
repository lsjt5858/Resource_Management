import AppKit
import ResourceCore
import SwiftUI

struct OptimizeCommandPage: View {
    let preview: Bool
    @ObservedObject var flow: OptimizeFlow
    @State private var confirm = false
    @FocusState private var closeFocused: Bool
    private let accent = Color(red: 0.78, green: 0.72, blue: 0.66)

    var body: some View {
        ZStack {
            switch flow.screen {
            case .details: detailPage
            case .tools:
                VStack(alignment: .leading, spacing: 0) {
                    Button("返回", action: flow.closeTools).padding(.horizontal, 24).padding(.top, 12)
                    MaintenanceAuditPage(preview: preview)
                }
            default: planetPage
            }
        }
        .onAppear { flow.enter(preview: preview) }
        .onDisappear { confirm = false; if !preview { flow.stop() } }
        .confirmationDialog("执行系统维护？", isPresented: $confirm, titleVisibility: .visible) {
            Button("执行维护") { if !preview { flow.start(.maintain) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本次将处理：\(flow.readySteps.map(\.title).joined(separator: "、"))。执行前会再次检查是否适用。")
        }
    }

    private var title: String {
        switch flow.screen {
        case .running: return flow.mode == .maintain ? "正在执行系统维护" : "正在检查系统维护"
        case .summary:
            if flow.interrupted { return flow.mode == .inspect ? "本轮检查已停止" : "本轮维护已停止" }
            if flow.mode == .inspect { return "系统检查完成" }
            if !flow.failed.isEmpty || flow.repairs.contains(where: { $0.observation.state == .failed }) { return "系统维护已结束，部分项目失败" }
            if !flow.rows.contains(where: { $0.observation.state == .done }) {
                return "本轮未执行维护"
            }
            return "系统维护完成"
        default: return "优化 Mac"
        }
    }

    private var planetPage: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let tight = size.height < 490
            let diameter = min(244, size.width * 0.27, size.height * 0.37)
            ZStack {
                DashboardCenterpiece(page: .optimize, diameter: diameter, previewPhase: preview ? 0.22 : nil)
                    .position(x: size.width / 2, y: size.height * 0.365)
                VStack(spacing: tight ? 6 : 10) {
                    Text(title).font(.system(size: tight ? 22 : 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                    caption
                    switch flow.screen {
                    case .running: history(tight: tight)
                    case .summary:
                        if flow.mode == .inspect {
                            if flow.canRequestMaintenance {
                                Button("执行系统维护") { confirm = true }
                                    .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview)).disabled(preview)
                            } else {
                                inspectionButton("重新检查")
                            }
                        } else {
                            Button("水星，休息吧", action: flow.rest)
                                .buttonStyle(MercuryButtonStyle()).accessibilityIdentifier("optimize.rest")
                        }
                    default:
                        inspectionButton("开始检查")
                    }
                }
                .frame(maxWidth: max(1, min(560, size.width - 48)))
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, size.height * (tight ? 0.57 : 0.653))
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func inspectionButton(_ title: String) -> some View {
        Button(title) { if !preview { flow.start(.inspect) } }
            .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview)).disabled(preview)
            .accessibilityIdentifier("optimize.inspect")
    }

    @ViewBuilder private var caption: some View {
        switch flow.screen {
        case .running:
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 5, height: 5)
                Text(flow.waiting ? "正在等待上一项操作结束" : (flow.stopping ? "完成当前项后停止" : flow.current?.title ?? "正在准备") + " · \(min(flow.rows.count + 1, flow.plan.count)) / \(flow.plan.count)")
                    .monospacedDigit()
                Button { flow.stop() } label: { Image(systemName: "stop.circle") }
                    .buttonStyle(.plain).disabled(flow.stopping || preview).help("停止本轮维护")
                    .accessibilityLabel(flow.stopping ? "正在停止" : "停止本轮维护")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        case .summary:
            OptimizeNavigationButton(id: "optimize.review",
                title: flow.mode == .inspect || flow.interrupted || flow.completed.isEmpty
                    ? "查看 \(flow.rows.count) 项检查详情" : "查看已完成的 \(flow.completed.count) 项维护",
                symbol: nil, action: flow.details)
                .fixedSize().frame(minHeight: 20)
        default:
            Text("先检查本机状态，再决定是否执行维护。").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func history(tight: Bool) -> some View {
        let lines = flow.rows.enumerated().flatMap { index, row -> [String] in
            let header = index == 0 || flow.rows[index - 1].step.group != row.step.group
            return (header ? [row.step.group] : []) + [row.step.title]
        }
        return VStack(alignment: .leading, spacing: tight ? 1 : 3) {
            ForEach(Array(lines.suffix(tight ? 4 : 7).enumerated()), id: \.offset) { _, line in
                HStack(spacing: 7) { Image(systemName: "checkmark").foregroundStyle(accent); Text(line) }
                    .font(.system(size: tight ? 10 : 11, weight: .medium)).lineLimit(1)
            }
        }.padding(.horizontal, 14).padding(.vertical, tight ? 5 : 8)
            .frame(width: tight ? 350 : 420, alignment: .leading)
            .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(DashboardTheme.line) }
            .foregroundStyle(.secondary)
            .accessibilityLabel("已检查项目：" + lines.suffix(7).joined(separator: "，"))
    }

    private var detailPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("优化详情").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(summaryLine).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                OptimizeNavigationButton(id: "optimize.details.close", title: "关闭优化详情",
                                         symbol: "xmark.circle.fill", action: flow.closeDetails)
                    .frame(width: 26, height: 26).focused($closeFocused)
            }.padding(.bottom, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !flow.repairs.isEmpty { section("修复小毛病", rows: flow.repairs) }
                    if !flow.completed.isEmpty { section("已完成", rows: flow.completed, grouped: true) }
                    if !flow.available.isEmpty { section("可执行维护", rows: flow.available, grouped: true) }
                    if !flow.skipped.isEmpty { section("跳过", rows: flow.skipped) }
                    if !flow.failed.isEmpty { section("失败", rows: flow.failed) }
                    if flow.interrupted { Text("本轮已停止，尚有 \(flow.plan.count - flow.rows.count) 项未检查。").font(.caption) }
                    Button("打开专项检查与维护…", action: flow.tools).buttonStyle(.link)
                        .accessibilityIdentifier("optimize.maintenanceAudit").padding(.vertical, 6)
                }.padding(.trailing, 2)
            }
        }
        .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { closeFocused = true }
        .onExitCommand(perform: flow.closeDetails)
    }

    private var summaryLine: String {
        if flow.mode == .inspect {
            let services = flow.readySteps.filter(\.repair).count
            return "已检查 \(flow.rows.count) 项 · 可执行 \(flow.available.count) 项维护" + (services > 0 ? " · 可刷新 \(services) 项服务" : "")
        }
        return "已优化 \(flow.completed.count) 项 · \(flow.skipped.count) 项跳过"
            + (flow.failed.isEmpty ? "" : " · \(flow.failed.count) 项失败")
    }

    private func section(_ title: String, rows: [OptimizeFlow.Row], grouped: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text(title).fontWeight(.semibold); Spacer(); Text("\(rows.count)").monospacedDigit() }
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.bottom, 8)
            Divider()
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if grouped && (index == 0 || rows[index-1].step.group != row.step.group) {
                    Text(row.step.group).font(.system(size: 13, weight: .semibold)).foregroundStyle(accent).padding(.top, 8)
                }
                HStack(spacing: 9) {
                    Image(systemName: symbol(row.observation.state)).frame(width: 13).foregroundStyle(accent)
                    Text(row.step.title)
                    Spacer(minLength: 8)
                    if !grouped || row.observation.state != .done || row.observation.reason != "已完成" {
                        Text(row.observation.reason).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }.font(.system(size: 13, weight: .medium)).padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                if !row.observation.details.isEmpty {
                    DisclosureGroup("查看检查依据") {
                        ForEach(Array(row.observation.details.enumerated()), id: \.offset) { _, detail in
                            Text(detail).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
        }
    }
    private func symbol(_ state: OptimizeObservation.State) -> String {
        switch state {
        case .done: "checkmark"
        case .failed, .unavailable: "exclamationmark.circle"
        default: "circle"
        }
    }
}

private struct MercuryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 0.82, green: 0.75, blue: 0.68))
            .frame(width: 236, height: 46)
            .background(.white.opacity(configuration.isPressed ? 0.15 : 0.09), in: Capsule()).contentShape(Capsule())
    }
}

/// Native borderless navigation controls retain their keyboard and accessibility actions in the full-page report.
private struct OptimizeNavigationButton: NSViewRepresentable {
    let id, title: String
    let symbol: String?
    let action: () -> Void

    final class Target: NSObject {
        var action: () -> Void = {}
        @objc func press() { action() }
    }
    func makeCoordinator() -> Target { Target() }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Target.press))
        button.isBordered = false
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setAccessibilityIdentifier(id)
        button.font = .systemFont(ofSize: 13, weight: .semibold)
        button.contentTintColor = .secondaryLabelColor
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.setAccessibilityLabel(title)
        if let symbol {
            button.title = ""
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        } else {
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor
            ])
        }
    }
}
