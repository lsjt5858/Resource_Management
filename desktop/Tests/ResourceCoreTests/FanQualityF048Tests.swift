import Foundation
import ResourceCore
#if !MOLE_MEMORY_CHECK
import Testing
@Test func fanPayloadQualityIsDistinctFromHardwarePresence() throws { try checkF048Fan() }
#endif

private enum F048CheckError: Error { case mismatch(String) }
func checkF048Fan() throws {
    let cases: [(String,FanSpeedReading)] = [("{}",.missing),(#"{"thermal":null}"#,.missing),(#"{"thermal":false}"#,.invalid),(#"{"thermal":{"fan_speed":null}}"#,.missing),(#"{"thermal":{"fan_speed":true}}"#,.invalid),(#"{"thermal":{"fan_speed":"2400"}}"#,.invalid),(#"{"thermal":{"fan_speed":1.5}}"#,.invalid),(#"{"thermal":{"fan_speed":-1}}"#,.invalid),(#"{"thermal":{"fan_speed":1e40}}"#,.invalid),(#"{"thermal":{"fan_speed":0,"battery_temp":40}}"#,.zeroUnverified),(#"{"thermal":{"fan_speed":2400}}"#,.reported(rpm:2400))]
    for (input,expected) in cases {
        let snap = try JSONDecoder().decode(Snapshot.self,from:Data(input.utf8)); let observed=snap.thermalEvidence
        guard observed.fanSpeedReading==expected, observed.reportedFanRPM==(expected == .reported(rpm:2400) ? 2400 : nil) else {throw F048CheckError.mismatch(input)}
    }
}
