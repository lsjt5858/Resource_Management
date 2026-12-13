import Foundation
import ResourceCore
import Testing

private func doctorSnapshot(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@Test func doctorPreviewUsesOnlyAllowlistedTypedFacts() throws {
    let snapshot = try doctorSnapshot(#"""
        {"health_score":0,"health_score_msg":"UNIQUE_HOST secret.invalid /Users/private",
         "hostname":"UNIQUE_HOST", "network":[{"name":"en0","ip":"192.0.2.100"}],
         "disks":[{"mount":"/Users/private","device":"serial-do-not-print","total":50,"used":20}],
         "memory":{"total":4096,"used":0,"pressure":"text-do-not-print","swap_available":true,"swap_total":0,"swap_used":0}}
        """#)
    #expect(snapshot.doctorPreview == """
        只读诊断预览（未执行专项检查）
        后端评分：0/100
        内存占用：0 / 4096 B
        内存压力：未核验
        交换空间：0 / 0 B
        根卷报告余量：未核验
        已核验评分提示：未核验
        系统权限：未执行专项检查
        """)
}

@Test(arguments: [#"{}"#, #"{"health_score":101,"memory":{"used":0,"total":0,"swap_available":false,"swap_used":0,"swap_total":0}}"#,
                  #"{"health_score":0.5,"memory":{"used":20,"total":10,"swap_available":true,"swap_used":2,"swap_total":1}}"#])
func doctorPreviewDoesNotReplaceMissingOrInvalidEvidenceWithZeros(_ json: String) throws {
    #expect(DoctorPreview.text(for: try doctorSnapshot(json)) == """
        只读诊断预览（未执行专项检查）
        后端评分：未核验
        内存占用：未核验
        内存压力：未核验
        交换空间：未核验
        根卷报告余量：未核验
        已核验评分提示：未核验
        系统权限：未执行专项检查
        """)
}
