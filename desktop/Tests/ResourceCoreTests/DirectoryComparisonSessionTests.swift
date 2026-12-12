import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func diskComparisonSessionPairsOnlyConsecutiveCompleteReports() throws { try checkDirectorySession() }
#endif

func checkDirectorySession() throws {
    func report(_ bytes: Int, child: Int = 0, path: String = "/fixture", state: String = "complete") throws -> DiskReport {
        let payload: [String: Any] = ["path": path,"total_size": bytes,"overview":false,"scan_status":state,"entries":[["name":"leaf","path":path+"/leaf","scan_status":state,"size":child,"is_dir":true]]]
        return try JSONDecoder().decode(DiskReport.self, from: JSONSerialization.data(withJSONObject:payload))
    }
    struct Mismatch: Error { let step: String }
    func expect(_ condition: Bool, _ step: String) throws { if !condition { throw Mismatch(step: step) } }
    var s = DirectoryComparisonSession()
    let a = try report(20, child: 5), b = try report(20, child: 8), c = try report(25, child: 9)
    s.accept(a, forSelectedPath: "/fixture"); try expect(s.result == nil, "first report")
    s.accept(b, forSelectedPath: "/fixture"); try expect(s.result?.total == .unchanged && s.result?.childIncreases?.first?.bytes == 3, "unchanged parent, growing child")
    s.accept(c, forSelectedPath: "/fixture"); try expect(s.result?.total == .increased(bytes:5) && s.result?.childIncreases?.first?.bytes == 1, "uses immediate predecessor")
    s.accept(try report(3, state: "partial"), forSelectedPath: "/fixture"); try expect(s.result == nil, "partial breaks pair")
    s.accept(b, forSelectedPath: "/fixture"); try expect(s.result == nil, "no bridging partial")
    s.accept(a, forSelectedPath: "/other"); try expect(s.result == nil, "selected path mismatch")
    s.accept(b, forSelectedPath: "/fixture"); try expect(s.result == nil, "no bridging foreign result")
    s.accept(c, forSelectedPath: "/fixture"); s.clear(); s.accept(c, forSelectedPath: "/fixture")
    try expect(s.result == nil,"folder transition or cancelled request discards old anchor")
}
