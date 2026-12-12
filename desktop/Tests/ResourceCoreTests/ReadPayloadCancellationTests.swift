import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func cliPayloadNeverDeliversAResponseFromACancelledDecode() async throws {
    try await checkReadPayloadCancellation()
}
#endif

private struct CancelsDuringDecode: Decodable, Sendable {
    init(from decoder: any Decoder) throws {
        withUnsafeCurrentTask { $0?.cancel() }
        _ = try decoder.singleValueContainer().decode(Int.self)
    }
}

func checkReadPayloadCancellation() async throws {
    enum Failure: Error { case validPayload, acceptedInvalidPayload, deliveredCancelledPayload }
    let valid = Data(#"{"health_score":84}"#.utf8)
    let snapshot = try ReadOnlyCLI.decodePayload(Snapshot.self, from: valid)
    let apps = try ReadOnlyCLI.decodePayload([InstalledApp].self, from: Data("[]".utf8))
    guard snapshot.health_score == 84, apps.isEmpty else { throw Failure.validPayload }
    do {
        _ = try ReadOnlyCLI.decodePayload(Snapshot.self, from: Data("not-json".utf8))
        throw Failure.acceptedInvalidPayload
    } catch CLIError.invalidJSON {}

    for payload in [valid, Data("not-json".utf8)] {
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ReadOnlyCLI.decodePayload(Snapshot.self, from: payload)
        }
        do { _ = try await alreadyCancelled.value; throw Failure.deliveredCancelledPayload }
        catch is CancellationError {}
    }
    for payload in [Data("1".utf8), Data(#""bad field""#.utf8)] {
        let cancelsDuringDecode = Task {
            try ReadOnlyCLI.decodePayload(CancelsDuringDecode.self, from: payload)
        }
        do { _ = try await cancelsDuringDecode.value; throw Failure.deliveredCancelledPayload }
        catch is CancellationError {}
    }
}
