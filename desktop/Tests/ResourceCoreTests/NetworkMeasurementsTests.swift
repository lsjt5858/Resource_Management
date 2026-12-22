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
}
