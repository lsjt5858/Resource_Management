import Foundation
import ResourceCore
import Testing

@Test func thermalEvidenceAcceptsOnlyReportedFanAndCoexistsWithBattery() throws {
    let data = Data(#"{"thermal":{"fan_speed":1400,"cpu_temp":88,"gpu_temp":72,"battery_temp":31.5}}"#.utf8)
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
    #expect(snapshot.thermalEvidence.reportedFanRPM == 1400)
    #expect(snapshot.batteryEvidence.power.batteryTempCelsius == 31.5)
}

@Test(arguments: [#"{}"#, #"{"thermal":null}"#, #"{"thermal":[]}"#,
                  #"{"thermal":{"fan_speed":0}}"#, #"{"thermal":{"fan_speed":-1}}"#,
                  #"{"thermal":{"fan_speed":"1400","cpu_temp":88}}"#,
                  #"{"thermal":{"fan_speed":9223372036854775808}}"#])
func thermalEvidenceDoesNotInferCoolingStateFromMissingOrInvalidRPM(_ json: String) throws {
    #expect(try JSONDecoder().decode(ThermalEvidence.self, from: Data(json.utf8)).reportedFanRPM == nil)
}
