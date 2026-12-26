import Foundation
import Testing
@testable import ResourceCore

@Suite struct NetworkMeasurementsTests {
    @Test func nettopUsesPairedCountersAndRejectsRestarts() throws {
        let text = """
        ,bytes_in,bytes_out,
        app.v2.15,1000,900,
        reset.20,100,200,
        quiet.21,0,0,
        ,bytes_in,bytes_out,
        reset.20,0,5,
        app.v2.15,1600,1000,
        quiet.21,0,0,
        new.22,1000000,1000,
        """
        let rows = try NetworkMeasurements.rates(text)
        #expect(rows.map(\.name) == ["app.v2", "quiet"])
        #expect(rows.map(\.receive) == [600.0, 0])
        #expect(rows.map(\.send) == [100.0, 0])
        #expect(throws: CLIError.self) { try NetworkMeasurements.rates(",bytes_in,bytes_out,\npartial.2,0,0,") }
    }

    @Test func speedParserKeepsMissingMetricsSeparate() throws {
        let result = try JSONDecoder().decode(NetworkMeasurements.Speed.self, from: Data(#"{"dl_throughput":123000000,"base_rtt":25.0,"test_endpoint":"discarded"}"#.utf8))
        #expect(result.down == 123_000_000)
        #expect(result.latency == 25)
        #expect(result.up == nil)
    }

    @Test func speedProgressDecodesOnlyCompleteMeasuredFields() async {
        let p = SpeedProgressParser()
        func feed(_ s: String) async -> NetworkMeasurements.Speed? { await p.consume(Data(s.utf8)) }
        #expect(await feed("\r\u{1b}[2K\rDownlink: 1.5 Mb") == nil)
        #expect(await feed("ps, 300 RPM - Uplink: 25 Kbps, 99 RPM\r") ==
                .init(down: 1_500_000, up: 25_000, latency: nil))
        #expect(await feed("Downlink: 12 Mbps - Uplink: 1 Mbps\rUplink: 0.2 Gbps\r") ==
                .init(down: nil, up: 200_000_000, latency: nil))
        #expect(await feed("Responsiveness: 21 milliseconds | 150 RPM\rDownlink capacity: 530 Mbps\n") == nil)
        #expect(await feed("Downlink: -4 Mbps - Uplink: inf Mbps\rDownlink: 50 RPM\r") == nil)
        #expect(await feed(String(repeating: "x", count: 1500) + "Downlink: 99 Mbps\rDownlink: 0 bps\r") ==
                .init(down: 0, up: nil, latency: nil))
    }

    @Test func cancellingLiveSpeedOutputStopsItsChild() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appendingPathComponent("pid")
        let received = folder.appendingPathComponent("received")
        let task = Task {
            try await BoundedReadCommand.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", """
                test -t 1 || exit 1
                echo $$ > "$1"
                printf 'Downlink: 12 Mbps - Uplink: 1 Mbps\\r'
                exec /bin/sleep 10
                """, "speed-fixture", pidFile.path], timeout: 5, cap: 8192,
                terminalReport: .init(fileArgument: { $0.path }, receive: { bytes in
                    if String(decoding: bytes, as: UTF8.self).contains("12 Mbps") {
                        try? Data().write(to: received)
                    }
                }))
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: received.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(FileManager.default.fileExists(atPath: received.path))
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
}
