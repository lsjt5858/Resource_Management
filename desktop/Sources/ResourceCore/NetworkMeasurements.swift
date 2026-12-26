import Foundation

/// System tools only; no remote addresses, connection records, or process arguments are retained.
public enum NetworkMeasurements {
    public struct ProcessRate: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let receive, send: Double
    }
    public struct Speed: Decodable, Sendable, Equatable {
        public let down, up, latency: Double?
        enum CodingKeys: String, CodingKey { case down = "dl_throughput", up = "ul_throughput", latency = "base_rtt" }
    }
    public typealias SampleHandler = @Sendable (Speed) async -> Void

    public static func speed(onSample: @escaping SampleHandler = { _ in }) async throws -> Speed {
        let parser = SpeedProgressParser()
        let result = try await BoundedReadCommand.run(
            URL(fileURLWithPath: "/usr/bin/networkQuality"), arguments: ["-M", "20"],
            timeout: 30, cap: 2_000_000,
            terminalReport: .init(fileArgument: { "-c" + $0.path }, receive: { bytes in
                if let sample = await parser.consume(bytes) { await onSample(sample) }
            }))
        guard result.status == 0 else { throw CLIError.failed(result.status) }
        let s = try JSONDecoder().decode(Speed.self, from: result.stdout)
        guard [s.down, s.up].contains(where: { ($0 ?? 0) > 0 }), [s.down,s.up,s.latency].compactMap({$0}).allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw CLIError.invalidJSON }
        return s
    }
    public static func processRates() async throws -> [ProcessRate] {
        let result = try await BoundedReadCommand.run(URL(fileURLWithPath: "/usr/bin/nettop"), arguments: ["-P", "-n", "-x", "-L", "2", "-s", "1", "-J", "bytes_in,bytes_out"], timeout: 8, cap: 2_000_000)
        guard result.status == 0 else { throw CLIError.failed(result.status) }
        return try rates(String(decoding: result.stdout, as: UTF8.self))
    }
    // nettop -L repeats its header at each sample. Default counters are cumulative, not rates.
    static func rates(_ csv: String) throws -> [ProcessRate] {
        var samples = [[String:(UInt64,UInt64)]]()
        for line in csv.split(whereSeparator: \.isNewline) {
            if line == ",bytes_in,bytes_out," { samples.append([:]); continue }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard !samples.isEmpty, cols.count == 4, let dot = cols[0].lastIndex(of:"."),
                  let pid = Int(cols[0][cols[0].index(after: dot)...]), pid >= 0,
                  let rx = UInt64(cols[1]), let tx = UInt64(cols[2]) else { continue }
            samples[samples.count-1][String(cols[0])] = (rx,tx)
        }
        guard samples.count == 2 else { throw CLIError.invalidJSON }
        var result = [ProcessRate]()
        for (id, now) in samples[1] {
            guard let old=samples[0][id], now.0 >= old.0, now.1 >= old.1, let dot=id.lastIndex(of:".") else { continue }
            result.append(.init(id:id, name:String(id[..<dot]), receive:Double(now.0-old.0), send:Double(now.1-old.1)))
        }
        return result.sorted { ($0.receive+$0.send) == ($1.receive+$1.send) ? $0.id < $1.id : ($0.receive+$0.send) > ($1.receive+$1.send) }
    }
}
