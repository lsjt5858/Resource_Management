import Foundation
import ResourceCore
import Testing
@testable import ResourceManagement

private let statusCheckout = ProcessInfo.processInfo.environment["RESOURCE_STATUS_CHECKOUT"]

@Test(.enabled(if: statusCheckout != nil, "Requires an isolated checkout with a freshly built bin/status-go"))
func liveStatusEvidenceReachesDesktopPresentation() async throws {
    let root = URL(fileURLWithPath: try #require(statusCheckout))
    let snapshot = try await ReadOnlyCLI(root: root).status()

    let health = snapshot.healthBreakdown
    let hasCurrentExplanation = health.state == .ready && !health.factors.isEmpty
        && health.score.map(Double.init) == snapshot.health_score
        && health.message == snapshot.health_score_msg
    try #require(hasCurrentExplanation, "The rebuilt backend must provide an explanation for this snapshot.")

    // A collection failure is valid data. A missing or contradictory contract is not.
    let compression = MemoryCompressionSummary(memory: snapshot.memory)
    let hasCurrentCompressionContract: Bool
    switch compression {
    case .verified(let bytes):
        hasCurrentCompressionContract = bytes == snapshot.memory?.compressed_bytes
    case .unavailable, .missing, .overflow:
        hasCurrentCompressionContract = snapshot.memory?.compressed_bytes == nil
    case .unverified:
        hasCurrentCompressionContract = false
    }
    #expect(hasCurrentCompressionContract, "Compression must report a verified value or an explicit collection outcome.")

    // The existing Go one-shot command primes its counters. Read the one
    // published aggregate without requiring traffic or logging actual rates.
    let network = snapshot.networkDetail
    let history = try #require(network.history, "The current status backend must emit paired aggregate points.")
    let rates = NetworkAggregateRates(snapshot: snapshot, locale: Locale(identifier: "en_US_POSIX"))
    let hasInterfaces = network.interfaces?.isEmpty == false
    #expect((rates.downloadText != "未知") == (hasInterfaces && history.rx.last.map { $0 > 0 } == true))
    #expect((rates.uploadText != "未知") == (hasInterfaces && history.tx.last.map { $0 > 0 } == true))

    let ranking = snapshot.processRanking
    let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0), "The rebuilt backend must provide a process ranking.")
    #expect(origin.end != .staleSample && origin.end != .unverifiedSample)
}
