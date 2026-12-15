import Foundation
import ResourceCore
import Testing

// F045 · `gpu` 数组解码预备层（仅消费既有 Go 合同字段，本轮不接可见 GPU 卡）。
// - usage `-1`（非 root 无 powermetrics）与 0 显存读数归为未核验 nil；
// - 显存/核心数只保留正值；空名与错类型不造值；
// - 坏元素单独丢弃，不拖垮同数组好行；数组缺整段为 nil，显式空数组为 []。

private func decodeGPU(_ json: String) throws -> [Snapshot.GPU]? {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    return snapshot.gpu
}

@Test func gpuF045RetainsNameCoresAndVendorNote() throws {
    let gpus = try #require(try decodeGPU(
        #"{"gpu":[{"name":"Apple M1 Pro","usage":-1,"memory_used":0,"memory_total":0,"core_count":16,"note":"sppci_vendor_Apple"}]}"#))
    let gpu = try #require(gpus.first)
    #expect(gpu.name == "Apple M1 Pro")
    #expect(gpu.coreCount == 16)
    #expect(gpu.note == "sppci_vendor_Apple")
    #expect(gpu.usagePercent == nil)
    #expect(gpu.memoryUsed == nil)
    #expect(gpu.memoryTotal == nil)
}

@Test func gpuF045RetainsValidUsageAndMemory() throws {
    let gpus = try #require(try decodeGPU(
        #"{"gpu":[{"name":"NVIDIA GPU","usage":62.5,"memory_used":2048,"memory_total":8192,"core_count":48,"note":"adapter"}]}"#))
    let gpu = try #require(gpus.first)
    #expect(gpu.usagePercent == 62.5)
    #expect(gpu.memoryUsed == 2048)
    #expect(gpu.memoryTotal == 8192)
}

@Test(arguments: [
    #"{"gpu":[{"name":"X","usage":-1,"memory_used":0,"memory_total":0,"core_count":0,"note":""}]}"#,
    #"{"gpu":[{"name":"X","usage":120,"memory_used":-1,"memory_total":8,"core_count":3,"note":"n"}]}"#,
])
func gpuF045RejectsOutOfRangeOrZero(_ json: String) throws {
    let gpus = try #require(try decodeGPU(json))
    let gpu = try #require(gpus.first)
    #expect(gpu.usagePercent == nil)
    #expect(gpu.memoryUsed == nil)
    #expect(gpu.coreCount == nil || gpu.coreCount! > 0)
}

@Test func gpuF045WrongTypeUsageKeepsValidMemory() throws {
    let gpus = try #require(try decodeGPU(
        #"{"gpu":[{"name":"X","usage":"62","memory_used":2,"memory_total":8,"core_count":3,"note":"n"}]}"#))
    let gpu = try #require(gpus.first)
    #expect(gpu.usagePercent == nil)
    #expect(gpu.memoryUsed == 2)
    #expect(gpu.memoryTotal == 8)
    #expect(gpu.coreCount == 3)
}

@Test func gpuF045BadElementIsDroppedAlone() throws {
    let gpus = try #require(try decodeGPU(
        #"{"gpu":[{"name":"Good","core_count":10},"not-an-object",{"usage":50}]}"#))
    #expect(gpus.count == 2)
    #expect(gpus[0].name == "Good")
    #expect(gpus[1].usagePercent == 50)
}

@Test func gpuF045AbsentSegmentIsNil() throws {
    #expect(try decodeGPU(#"{"cpu":{}}"#) == nil)
}

@Test func gpuF045ExplicitEmptyArrayStaysEmpty() throws {
    #expect(try decodeGPU(#"{"gpu":[]}"#) == [])
}
