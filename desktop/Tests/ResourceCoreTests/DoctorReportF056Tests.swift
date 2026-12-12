import Foundation
import ResourceCore
#if !MOLE_MEMORY_CHECK
import Testing
@Test func doctorReportSerializesOnlyAllowlistedEvidence() throws { try checkF056Report() }
#endif

private enum F056CheckError: Error { case mismatch(String) }
func checkF056Report() throws {
    let raw = #"{"health_score":0,"health_score_msg":"PII","hostname":"PII","memory":{"total":4096,"used":0,"swap_available":true,"swap_total":0,"swap_used":0,"pressure":"PII"},"network":[{"name":"PII","ip":"192.0.2.1"}]}"#
    let snap=try JSONDecoder().decode(Snapshot.self,from:Data(raw.utf8));let report=DoctorReport(snapshot:snap)
    let json=String(decoding:try report.jsonData(),as:UTF8.self)
    guard json == #"{"memoryBytes":{"total":4096,"used":0},"schemaVersion":1,"score":0,"swapBytes":{"total":0,"used":0}}"#,
          !snap.doctorPreview.contains("PII"), snap.doctorPreview.contains("0 / 0 B"), try report.jsonData() == report.jsonData() else {throw F056CheckError.mismatch("allowlist, deterministic order or exact zeros")}
    let unknown=try JSONDecoder().decode(Snapshot.self,from:Data(#"{"health_score":101,"memory":{"total":1,"used":2,"swap_available":false,"swap_total":0,"swap_used":0}}"#.utf8))
    guard String(decoding:try DoctorReport(snapshot:unknown).jsonData(),as:UTF8.self) == #"{"schemaVersion":1}"# else { throw F056CheckError.mismatch("unknown must be omitted") }
}
