import Foundation
import ResourceCore
#if !MOLE_MEMORY_CHECK
import Testing
@Test func comparableImmediateChildRanking() throws { try checkF038Children() }
#endif

private enum F038CheckError: Error { case mismatch(String) }
func checkF038Children() throws {
    func row(_ path: String, _ size: Int64, _ status: String = "complete", _ dir: Bool = true) -> [String: Any] {
        ["name":"unused", "path":path, "scan_status":status, "size":NSNumber(value:size), "is_dir":dir]
    }
    func report(_ rows: [[String: Any]]?, _ root: String = "/p", _ status: String = "complete") throws -> DiskReport {
        var fields: [String: Any] = ["path":root,"total_size":NSNumber(value:Int64.max),"scan_status":status,"overview":false]; fields["entries"] = rows
        return try JSONDecoder().decode(DiskReport.self,from:JSONSerialization.data(withJSONObject:fields))
    }
    let one="/p/é", two="/p/e\u{301}"
    let a=[row(one,1),row(two,2),row("/p/a",0),row("/p/b",1),row("/p/b",2),row("/p/c",0,"partial"),row("/p/d",0),row("/p/nested/z",0),row("/px/q",0),row("/p/removed",9)]
    let b=[row(two,7),row(one,6),row("/p/a",.max),row("/p/b",10),row("/p/c",10),row("/p/d",9,"complete",false),row("/p/nested/z",9),row("/px/q",9),row("/p/new",18)]
    let old=try report(a), now=try report(b)
    guard let ranked=DirectoryGrowth.largestChildIncreases(earlier:old,later:now,limit:10), ranked.map(\.bytes)==[UInt64(Int64.max),5,5], ranked.map({Data($0.path.utf8)})==["/p/a",two,one].map({Data($0.utf8)}) else { throw F038CheckError.mismatch("ranking or duplicate/type/coverage/scope gating") }
    guard DirectoryGrowth.largestChildIncreases(earlier:old,later:now,limit:1)?.count==1,
          DirectoryGrowth.largestChildIncreases(earlier:old,later:try report(nil),limit:2)==nil,
          DirectoryGrowth.largestChildIncreases(earlier:old,later:try report([],"/other"),limit:2)==nil,
          DirectoryGrowth.largestChildIncreases(earlier:old,later:try report([]),limit:2)==[],
          DirectoryGrowth.largestChildIncreases(earlier:old,later:try report([],"/p","partial"),limit:2)==nil else { throw F038CheckError.mismatch("coverage or bounds") }
}
