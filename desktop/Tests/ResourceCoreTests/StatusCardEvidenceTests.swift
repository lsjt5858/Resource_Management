import Foundation
import ResourceCore
import Testing

@Test func hardwareEvidenceDecodesTrimmedHardwareAndUptimeFields() throws {
    let json = #"""
        {"hardware":{"model":" MacBook Pro ","cpu_model":"Apple M1 Pro","total_ram":"32.0 GB",
                     "os_version":"macOS 15.7.3","disk_size":"460.4 GB","refresh_rate":""},
         "uptime":"1d 9h","uptime_seconds":120012}
        """#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    let evidence = snapshot.hardwareEvidence
    #expect(evidence.hardware?.chipName == "Apple M1 Pro")
    #expect(evidence.hardware?.model == "MacBook Pro")
    #expect(evidence.hardware?.totalRAM == "32.0 GB")
    #expect(evidence.hardware?.osVersion == "macOS 15.7.3")
    #expect(evidence.hardware?.diskSize == "460.4 GB")
    #expect(evidence.hardware?.refreshRate == nil)
    #expect(evidence.uptime == "1d 9h")
    #expect(evidence.uptimeSeconds == 120012)
}

@Test(arguments: [
    #"{}"#,
    #"{"hardware":null,"uptime":null}"#,
    #"{"hardware":[]}"#,
    #"{"hardware":{"cpu_model":42,"total_ram":"","os_version":"with\ncontrol"},"uptime":"  "}"#,
    #"{"hardware":{"cpu_model":{"name":"Apple M1"}},"uptime_seconds":-1}"#,
    #"{"uptime_seconds":"3600"}"#
])
func hardwareEvidenceDropsEmptyInvalidAndMistypedFields(json: String) throws {
    let evidence = try JSONDecoder().decode(HardwareEvidence.self, from: Data(json.utf8))
    #expect(evidence.hardware == nil)
    #expect(evidence.uptime == nil)
    #expect(evidence.uptimeSeconds == nil)
}

@Test func hardwareEvidenceKeepsGoodFieldsWhenSiblingsAreInvalid() throws {
    let json = #"{"hardware":{"cpu_model":"Apple M1 Pro","total_ram":42,"os_version":"macOS 15"},"uptime":42}"#
    let evidence = try JSONDecoder().decode(HardwareEvidence.self, from: Data(json.utf8))
    #expect(evidence.hardware?.chipName == "Apple M1 Pro")
    #expect(evidence.hardware?.totalRAM == nil)
    #expect(evidence.hardware?.osVersion == "macOS 15")
    #expect(evidence.uptime == nil)
}

@Test func thermalTemperaturesRequirePositiveValidCelsius() throws {
    let valid = try JSONDecoder().decode(ThermalEvidence.self, from: Data(
        #"{"thermal":{"fan_speed":1400,"cpu_temp":58.4,"gpu_temp":55,"battery_temp":31.5}}"#.utf8))
    #expect(valid.cpuTempCelsius == 58.4)
    #expect(valid.gpuTempCelsius == 55)
    #expect(valid.reportedFanRPM == 1400)

    let zero = try JSONDecoder().decode(ThermalEvidence.self, from: Data(
        #"{"thermal":{"fan_speed":0,"cpu_temp":0,"gpu_temp":0}}"#.utf8))
    #expect(zero.cpuTempCelsius == nil)
    #expect(zero.gpuTempCelsius == nil)

    for body in [#"{"thermal":{"cpu_temp":-1,"gpu_temp":121}}"#,
                 #"{"thermal":{"cpu_temp":"58","gpu_temp":null}}"#,
                 #"{"thermal":null}"#,
                 #"{}"#] {
        let evidence = try JSONDecoder().decode(ThermalEvidence.self, from: Data(body.utf8))
        #expect(evidence.cpuTempCelsius == nil)
        #expect(evidence.gpuTempCelsius == nil)
    }
}
