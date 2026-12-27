import Combine
import Foundation
import ResourceCore

@MainActor
final class OptimizeFlow: ObservableObject {
    enum Screen { case landing, running, summary, details, tools }
    struct Row: Identifiable, Equatable {
        let step: OptimizeStep
        let observation: OptimizeObservation
        var id: OptimizeStep { step }
    }
    typealias Worker = @Sendable (OptimizeStep, OptimizeLocalPass.Mode) async throws -> OptimizeObservation
    @Published private(set) var screen = Screen.landing
    @Published private(set) var mode = OptimizeLocalPass.Mode.inspect
    @Published private(set) var rows: [Row] = []
    @Published private(set) var current: OptimizeStep?
    @Published private(set) var interrupted = false
    @Published private(set) var stopping = false
    @Published private(set) var waiting = false
    private(set) var plan: [OptimizeStep] = []
    private var job: Task<Void, Never>?
    private var generation = UUID()
    var completed: [Row] { rows.filter { !$0.step.repair && $0.observation.state == .done } }
    var repairs: [Row] { rows.filter(\.step.repair) }
    var skipped: [Row] {
        let order: [OptimizeStep] = [.savedWindows,.quarantine,.databases,.sharedLists,.agents,.preferences,.oldNotifications,
                                     .spotlightRules,.login,.overrides,.images,.commands,.openWith,.memory,.permissions,.periodic,.quickLook,.thumbnails]
        let found = Dictionary(uniqueKeysWithValues: rows.filter { !$0.step.repair && [.skipped, .unavailable, .review].contains($0.observation.state) }.map { ($0.step, $0) })
        return order.compactMap { found[$0] }
    }
    var failed: [Row] { rows.filter { !$0.step.repair && $0.observation.state == .failed } }
    var available: [Row] { rows.filter { !$0.step.repair && $0.observation.state == .ready } }
    var readySteps: [OptimizeStep] { rows.compactMap { $0.observation.state == .ready ? $0.step : nil } }
    var canRequestMaintenance: Bool {
        screen == .summary && mode == .inspect && !interrupted && !readySteps.isEmpty
    }
    var coversNavigation: Bool { screen == .details || screen == .tools }
    private let worker: Worker
    private let steps: () -> [OptimizeStep]

    init(steps: @escaping () -> [OptimizeStep] = { OptimizeStep.localPlan }, worker: @escaping Worker = OptimizeLocalPass.perform) {
        self.steps = steps; self.worker = worker
    }

    func enter(preview: Bool) {
        guard !preview, job == nil, screen != .landing else { return }
        showLanding()
    }

    @discardableResult
    func start(_ next: OptimizeLocalPass.Mode) -> Task<Void, Never>? {
        guard job == nil, next != .maintain || canRequestMaintenance else { return nil }
        // Use exactly the reviewed report for this confirmation. Only ready steps
        // reach the maintenance worker, which checks them again before acting.
        let review = next == .maintain ? rows : []
        let retained = Dictionary(uniqueKeysWithValues: review.filter { $0.observation.state != .ready }
            .map { ($0.step, $0.observation) })
        let ticket = UUID()
        generation = ticket; plan = next == .maintain ? review.map(\.step) : steps()
        mode = next; rows = []; interrupted = false; stopping = false
        waiting = next == .maintain
        current = waiting ? nil : plan.first; screen = .running
        let task = Task { @MainActor in
            if next == .maintain {
                _ = await OperationQueueCenterController.shared.enqueue(kind: .optimize, title: "系统维护") { [self] in
                    guard generation == ticket, !stopping else { return .skipped("已停止") }
                    waiting = false
                    await process(ticket, next, retaining: retained)
                    if rows.contains(where: { $0.observation.state == .failed }) { return .failed("部分维护未成功") }
                    if rows.count < plan.count { return .skipped("本轮提前停止") }
                    let changed = rows.filter { $0.observation.state == .done }.count
                    return changed > 0 ? .completed("已执行 \(changed) 项刷新") : .skipped("没有执行刷新")
                }
            } else { await process(ticket, next) }
            guard generation == ticket else { return }
            interrupted = rows.count < plan.count
            current = nil; waiting = false; stopping = false; job = nil; screen = .summary
        }
        job = task
        return task
    }

    private func process(_ ticket: UUID, _ mode: OptimizeLocalPass.Mode, retaining: [OptimizeStep: OptimizeObservation] = [:]) async {
        let deadline = ContinuousClock.now + .seconds(55)
        for step in plan {
            guard generation == ticket, !Task.isCancelled, !stopping else { return }
            current = step
            let value: OptimizeObservation
            if let reviewed = retaining[step] {
                value = reviewed
            } else if ContinuousClock.now >= deadline {
                value = .init(.unavailable, "本轮检查预算已用完，未核实")
            } else {
                do { value = try await worker(step, mode) }
                catch is CancellationError { return }
                catch { value = .init(mode == .inspect ? .unavailable : .failed, "未能完成此项；可重新检查") }
            }
            guard generation == ticket, !Task.isCancelled else { return }
            rows.append(Row(step: step, observation: value))
        }
    }

    func stop() {
        guard job != nil else { return }
        if mode == .maintain && !waiting {
            // Finish the current action and record its outcome before stopping the queue.
            stopping = true
        } else {
            generation = UUID(); job?.cancel(); job = nil; current = nil; waiting = false; interrupted = true; screen = .summary
        }
    }
    func details() { if screen == .summary { screen = .details } }
    func closeDetails() { if screen == .details { screen = .summary } }
    func tools() { if screen == .details || screen == .landing { fromTools = screen; screen = .tools } }
    private var fromTools = Screen.details
    func closeTools() { if screen == .tools { screen = fromTools } }
    func rest() { if screen == .summary { showLanding() } }
    private func showLanding() {
        mode = .inspect; rows = []; plan = []; interrupted = false; screen = .landing
    }
}
