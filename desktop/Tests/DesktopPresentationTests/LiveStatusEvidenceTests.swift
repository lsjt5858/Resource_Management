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
}
