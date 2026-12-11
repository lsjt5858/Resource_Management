import Foundation
import ResourceCore
import Testing

@Test func f050ReadOnlyStatusCarriesBluetoothEvidence() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("resource-f050-fixture-\(UUID())")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("bin/status-go")
    let script = """
        #!/bin/sh
        test "$#" = 1 && test "$1" = --json && test "$MOLE_TEST_NO_AUTH" = 1 || exit 90
        printf '%s' '{"health_score":84,"bluetooth":[{"name":"Fixture Mouse","connected":true,"battery":"0%"}]}'
        """
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    let snapshot = try await ReadOnlyCLI(root: root).status()
    #expect(snapshot.health_score == 84)
    let devices = try #require(snapshot.bluetooth)
    try #require(devices.count == 1)
    #expect(devices[0].name == "Fixture Mouse")
    #expect(devices[0].connected == true)
    #expect(devices[0].battery?.map(\.component) == [.device])
    #expect(devices[0].battery?.map(\.percent) == [0])
}

private func f050Snapshot(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@Test(arguments: [
    #"{}"#, #"{"bluetooth":null}"#, #"{"bluetooth":{}}"#,
    #"{"bluetooth":[null,42,{"name":false},{"name":"   "} ]}"#,
    #"{"bluetooth":[{"name":"No Bluetooth info","connected":false,"battery":""}]}"#,
])
func f050UnavailableListDoesNotBecomeAnEmptyList(_ json: String) throws {
    let snapshot = try f050Snapshot(json)
    #expect(snapshot.bluetooth == nil)
}

@Test(arguments: [
    #"{"bluetooth":[]}"#,
    #"{"bluetooth":[{"name":"No devices","connected":false,"battery":""}]}"#,
])
func f050ExplicitEmptyListStaysEmpty(_ json: String) throws {
    let snapshot = try f050Snapshot(json)
    #expect(snapshot.bluetooth?.isEmpty == true)
}

@Test func f050OverallAndNamedComponentsStaySeparate() throws {
    let snapshot = try f050Snapshot(#"""
        {"bluetooth":[
            {"name":"Fixture Headset","connected":true,"battery":"70%, Main 71%, Left 0%, Right 100%, Case 80%, Aux 30%, Secondary 40%"},
            {"name":"Fixture Headset","connected":false,"battery":"62%"},
            {"name":"Fixture Single Bud","connected":true,"battery":"Left 95%"},
            {"name":"Fixture Case","connected":false,"battery":"Case 45%"}
        ]}
        """#)
    let devices = try #require(snapshot.bluetooth)
    try #require(devices.count == 4)
    #expect(devices.map(\.name) == ["Fixture Headset", "Fixture Headset", "Fixture Single Bud", "Fixture Case"])
    #expect(devices.map(\.connected) == [true, false, true, false])
    #expect(devices.map { $0.battery?.map(\.component) } ==
        [[.device, .main, .left, .right, .chargingCase], [.device], [.left], [.chargingCase]])
    #expect(devices.map { $0.battery?.map(\.percent) } == [[70, 71, 0, 100, 80], [62], [95], [45]])
}

@Test func f050MalformedFieldsDoNotEraseValidRowsOrOtherMetrics() throws {
    let snapshot = try f050Snapshot(#"""
        {"health_score":84,"cpu":{"usage":32},"bluetooth":[
            null, false, {"name":4}, {"name":"Invalid\nName","battery":"50%"},
            {"name":"02:00:00:00:00:01","connected":false,"battery":""},
            {"name":"02:00:00:00:00:02 (random)","connected":false,"battery":""},
            {"name":"02-00-00-00-00-03","connected":false,"battery":""},
            {"name":"Fixture Mixed","connected":"yes","battery":"Left -1%, Right 0%, Case Unknown",
             "address":"02:00:00:00:00:04","serial_number":"FIXTURE-PRIVATE"},
            {"name":"Fixture Missing","connected":false,"battery_percent":0},
            {"name":"Fixture Null","connected":true,"battery":null},
            {"name":"Fixture Invalid","connected":true,"battery":0},
            {"name":"Fixture Empty","connected":true,"battery":""},
            {"name":"No devices","connected":true,"battery":"12%"}
        ]}
        """#)
    #expect(snapshot.health_score == 84)
    #expect(snapshot.cpu?.usage == 32)
    let devices = try #require(snapshot.bluetooth)
    try #require(devices.map(\.name) ==
        ["Fixture Mixed", "Fixture Missing", "Fixture Null", "Fixture Invalid", "Fixture Empty", "No devices"])
    #expect(devices.map(\.connected) == [nil, false, true, true, true, true])
    #expect(devices.map { $0.battery?.map(\.component) } == [[.right], nil, nil, nil, nil, [.device]])
    #expect(devices.map { $0.battery?.map(\.percent) } == [[0], nil, nil, nil, nil, [12]])
}

@Test(arguments: [
    "0", "101%", "-1%", "0x19", "50.5%", " 0%", "0% charged",
    "Left -0%", "Aux 70%", "Left N/A, 60%", "Left 0%, Left 90%",
])
func f050UnverifiedValuesDoNotBecomeBatteryReadings(_ battery: String) throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "bluetooth": [["name": "Fixture Device", "connected": true, "battery": battery]],
    ])
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
    let devices = try #require(snapshot.bluetooth)
    try #require(devices.count == 1)
    #expect(devices[0].battery == nil)
}
