import Foundation
import CryptoKit
import Testing
@testable import ResourceManagement
@testable import ResourceCore

@MainActor @Suite struct PhysicalFanTests {
    @Test func measuredZeroAndMissingAreDifferentAndNeverAnimate() throws {
        let d=Data(#"[{"id":0,"rpm":0,"min_rpm":1500,"max_rpm":5000,"target_rpm":1500,"mode":"auto","tach_readable":true},{"id":1,"rpm":1400,"min_rpm":1500,"max_rpm":5000,"target_rpm":1500,"mode":"auto","tach_readable":false}]"#.utf8)
        let fs=try PhysicalFan.decode(d); #expect(fs[0].measuredRPM == 0); #expect(fs[1].measuredRPM == nil)
        #expect(fs.allSatisfy { $0.visualTurnsPerSecond == 0 })
        let live=try PhysicalFan.decode(Data(String(decoding:d,as:UTF8.self).replacingOccurrences(of:"\"rpm\":0",with:"\"rpm\":1844").utf8)); #expect(live[0].visualTurnsPerSecond > 0)
        #expect(throws: (any Error).self) { try PhysicalFan.decode(Data(String(decoding:d,as:UTF8.self).replacingOccurrences(of:"\"id\":1",with:"\"id\":0").utf8)) }
    }

    @Test func persistentSessionSwitchesTierAndRestoresOnlyWhenRequested() throws {
        // Exercise the production broker shell as an ordinary user with a mock engine.
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("fan-session-test-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let state=root.appendingPathComponent("state"), log=root.appendingPathComponent("log")
        let targetFile=root.appendingPathComponent("target"), rejectTarget=root.appendingPathComponent("reject-target")
        let fake=root.appendingPathComponent("mock"), session=root.appendingPathComponent("session")
        try fm.createDirectory(at:session,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try Data().write(to:session.appendingPathComponent("command"))
        try Data("auto".utf8).write(to:state)
        try Data("1900".utf8).write(to:targetFile)
        let mock="""
        #!/bin/sh
        test "$HOME" = "${0%/*}" || exit 89
        /bin/mkdir -p "$HOME/.mactop"
        mode=$(/bin/cat '\(state.path)')
        case "$1" in
        --fan-set)
            printf 'set %s\\n' "$2" >>'\(log.path)'
            printf manual >'\(state.path)'
            if test "$2" = max; then printf 5000 >'\(targetFile.path)'; else printf 3600 >'\(targetFile.path)'; fi
            if test -e '\(rejectTarget.path)'; then printf 1500 >'\(targetFile.path)'; fi
            printf '[{"id":0,"mode":"manual","rpm":2400,"target_rpm":%s,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]\\n' "$(/bin/cat '\(targetFile.path)')"
            test ! -e '\(rejectTarget.path)' ;;
        --fan-auto)
            printf 'reset\\n' >>'\(log.path)'
            printf auto >'\(state.path)' ;;
        --fan-status)
            mode=$(/bin/cat '\(state.path)')
            if test "$mode" = manual; then target=$(/bin/cat '\(targetFile.path)'); rpm=2400; else target=1900; rpm=1800; fi
            printf '[{"id":0,"mode":"%s","rpm":%s,"target_rpm":%s,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]' "$mode" "$rpm" "$target";;
        *) exit 1;;
        esac
        """
        try Data(mock.utf8).write(to:fake);try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:fake.path)
        let sha=SHA256.hash(data:Data(mock.utf8)).map{String(format:"%02x",$0)}.joined()
        let script=FanBurst.sessionShell()
            .replacingOccurrences(of:"/private/var/run",with:root.path)
            .replacingOccurrences(of:PhysicalFanEngine.digest,with:sha)
            .replacingOccurrences(of:"/bin/sleep 0.2",with:"/bin/sleep 0.02")
            .replacingOccurrences(of:"/bin/sleep 0.1",with:"/bin/sleep 0.01")
            .replacingOccurrences(of:"/bin/sleep 1",with:"/bin/sleep 0")
        let process=Process(); process.executableURL=URL(fileURLWithPath:"/bin/sh")
        process.arguments=["-c",script,"fan-session-test",fake.path,session.path,String(getpid())]
        process.standardOutput=FileHandle.nullDevice; process.standardError=FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        func send(_ id:Int,_ action:String) -> String {
            try? Data("\(id) \(action)\n".utf8).write(to:session.appendingPathComponent("command"),options:.atomic)
            let deadline=Date().addingTimeInterval(15)
            while Date() < deadline {
                if let text=try? String(contentsOf:session.appendingPathComponent("response"),encoding:.utf8) {
                    let fields=text.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:" ",maxSplits:1)
                    if fields.count==2, fields[0]==String(id) { return String(fields[1]) }
                }
                usleep(20_000)
            }
            return "TIMEOUT"
        }
        #expect(send(1,"cooling")=="OK")
        #expect(try String(contentsOf:targetFile,encoding:.utf8)=="3600")
        #expect(send(2,"strong")=="OK")
        #expect(try String(contentsOf:targetFile,encoding:.utf8)=="5000")
        #expect(send(3,"cooling")=="OK")
        #expect(try String(contentsOf:targetFile,encoding:.utf8)=="3600")
        #expect(send(4,"auto")=="OK")
        #expect(try String(contentsOf:state,encoding:.utf8)=="auto")
        #expect(send(5,"cooling")=="OK")
        #expect(try String(contentsOf:state,encoding:.utf8)=="manual")
        try Data().write(to:rejectTarget)
        #expect(send(6,"strong")=="ERR:78")
        #expect(try String(contentsOf:state,encoding:.utf8)=="auto")
        try fm.removeItem(at:rejectTarget)
        #expect(send(7,"strong")=="OK")
        #expect(try String(contentsOf:targetFile,encoding:.utf8)=="5000")
        #expect(send(8,"quit")=="OK")
        process.waitUntilExit()
        #expect(process.terminationStatus==0)
        #expect(try String(contentsOf:state,encoding:.utf8)=="auto")
        let expected="set 60%\nset max\nset 60%\nreset\nset 60%\nset max\nreset\nset max\nreset\n"
        #expect(try String(contentsOf:log,encoding:.utf8)==expected)
        #expect(try fm.contentsOfDirectory(atPath:root.path).allSatisfy { !$0.hasPrefix("resourcefan.") && $0 != "resource-management-fan-burst" })
    }

    @Test func activeCoolingStillOffersStrongAndAutoWithoutReenteringAuthorization() throws {
        func measured(_ mode: String, leftTarget: Int, rightTarget: Int) throws -> [PhysicalFan] {
            try PhysicalFan.decode(Data("""
            [{"id":0,"rpm":1530,"min_rpm":1499,"max_rpm":4296,"target_rpm":\(leftTarget),"mode":"\(mode)","tach_readable":true},
             {"id":1,"rpm":1640,"min_rpm":1499,"max_rpm":4744,"target_rpm":\(rightTarget),"mode":"\(mode)","tach_readable":true}]
            """.utf8))
        }
        let auto = try measured("auto", leftTarget: 1522, rightTarget: 1643)
        let cooling = try measured("manual", leftTarget: 3177, rightTarget: 3446)
        #expect(FanBurst.selectable(.strong, fans: cooling, activeTier: .cooling, busy: false))
        #expect(!FanBurst.selectable(.cooling, fans: cooling, activeTier: .cooling, busy: false))
        #expect(FanBurst.canReturnToAuto(fans: cooling, busy: false))
        #expect(!FanBurst.selectable(.strong, fans: cooling, activeTier: .cooling, busy: true))
        #expect(!FanBurst.canReturnToAuto(fans: cooling, busy: true))
        #expect(FanBurst.selectable(.cooling, fans: auto, activeTier: nil, busy: false))
        #expect(FanBurst.selectable(.strong, fans: auto, activeTier: nil, busy: false))
        #expect(!FanBurst.canReturnToAuto(fans: auto, busy: false))
        #expect(FanBurst.canReturnToAuto(fans: auto, busy: false, needsRestoreCheck: true))
    }

    @Test func controlReceiptDistinguishesAuthorizationWriteAndReadback() throws {
        try FanBurst.Failure.decode("RM_FAN_RESULT:0\n")
        #expect(throws: FanBurst.Failure.authorizationCancelled) { try FanBurst.Failure.decode("RM_FAN_AUTH:-128\n") }
        #expect(throws: FanBurst.Failure.busy) { try FanBurst.Failure.decode("RM_FAN_RESULT:73") }
        #expect(throws: FanBurst.Failure.writeFailed) { try FanBurst.Failure.decode("RM_FAN_RESULT:75") }
        #expect(throws: FanBurst.Failure.restoreNotConfirmed) { try FanBurst.Failure.decode("RM_FAN_RESULT:76") }
        #expect(throws: FanBurst.Failure.targetNotConfirmed) { try FanBurst.Failure.decode("RM_FAN_RESULT:78") }
        #expect(throws: FanBurst.Failure.modeNotConfirmed) { try FanBurst.Failure.decode("RM_FAN_RESULT:80") }
        #expect(throws: FanBurst.Failure.unconfirmed) { try FanBurst.Failure.decode("RM_FAN_RESULT:0\nextra") }
    }

    @Test func unprivilegedReceiptReturnsTheShellStageWithoutLeakingOutput() throws {
        let script = FanBurst.appleScript.replacingOccurrences(of: " with administrator privileges", with: "")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script, #"[ "$1" = "/path with spaces/it's fan" ] || exit 74; printf 'ignored'; exit 78"#, "/path with spaces/it's fan"]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(throws: FanBurst.Failure.targetNotConfirmed) { try FanBurst.Failure.decode(String(decoding: data, as: UTF8.self)) }
    }

    @Test func unprivilegedBrokerInvocationQuotesSessionArguments() throws {
        let script = FanBurst.appleScript.replacingOccurrences(of: " with administrator privileges", with: "")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script, #"[ "$1" = "/engine path" ] && [ "$2" = "/session/in put" ] && [ "$3" = "12345" ] || exit 74"#,
                       "/engine path", "/session/in put", "12345"]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        try FanBurst.Failure.decode(String(decoding: data, as: UTF8.self))
    }

    @Test func tierTargetsUseEachFanRangeAndVerifyBeforeHighlighting() throws {
        func measured(_ mode: String, leftTarget: Int, rightTarget: Int) throws -> [PhysicalFan] {
            try PhysicalFan.decode(Data("""
            [{"id":0,"rpm":1530,"min_rpm":1499,"max_rpm":4296,"target_rpm":\(leftTarget),"mode":"\(mode)","tach_readable":true},
             {"id":1,"rpm":1640,"min_rpm":1499,"max_rpm":4744,"target_rpm":\(rightTarget),"mode":"\(mode)","tach_readable":true}]
            """.utf8))
        }
        let auto = try measured("auto", leftTarget: 1522, rightTarget: 1643)
        #expect(auto.map(FanBurst.Tier.cooling.targetRPM(for:)) == [3177, 3446])
        #expect(auto.map(FanBurst.Tier.strong.targetRPM(for:)) == [4296, 4744])
        #expect(FanBurst.Tier.cooling.canApply(to: auto))
        #expect(!FanBurst.Tier.cooling.matchesReadback(auto))
        let low = try measured("manual", leftTarget: 3177, rightTarget: 3446)
        #expect(FanBurst.Tier.cooling.matchesReadback(low))
        #expect(!FanBurst.Tier.strong.matchesReadback(low))
        let high = try measured("auto", leftTarget: 4296, rightTarget: 4744)
        #expect(!FanBurst.Tier.cooling.canApply(to: high))
    }

    @Test func systemModeIsDistinctAndAllowsManualTakeover() throws {
        let idle = Data(#"[{"id":0,"rpm":0,"min_rpm":1499,"max_rpm":4296,"target_rpm":0,"mode":"auto","tach_readable":false},{"id":1,"rpm":0,"min_rpm":1499,"max_rpm":4744,"target_rpm":0,"mode":"auto","tach_readable":false}]"#.utf8)
        let system = try PhysicalFan.decode(idle).map { $0.withRawMode(3) }
        #expect(system.map(\.controlMode) == [.system, .system])
        // System Mode can be taken over; strong needs only valid limits, cooling still
        // requires a readable current RPM so it never slows an already-faster fan.
        #expect(FanBurst.Tier.strong.canApply(to: system))
        #expect(!FanBurst.Tier.cooling.canApply(to: system))
        try FanBurst.preflight(.boost(.strong), fans: system)
        #expect(throws: FanBurst.Failure.preflight) { try FanBurst.preflight(.boost(.cooling), fans: system) }
        try FanBurst.preflight(.restore, fans: system)
        let systemReadable = try PhysicalFan.decode(Data(#"[{"id":0,"rpm":1500,"min_rpm":1499,"max_rpm":4296,"target_rpm":1500,"mode":"auto","tach_readable":true}]"#.utf8)).map { $0.withRawMode(3) }
        #expect(FanBurst.Tier.cooling.canApply(to: systemReadable))
        let auto = try PhysicalFan.decode(idle).map { $0.withRawMode(0) }
        #expect(auto.map(\.controlMode) == [.auto, .auto])
        #expect(FanBurst.Tier.strong.canApply(to: auto))
        try FanBurst.preflight(.boost(.strong), fans: auto)
        let manual = try PhysicalFan.decode(Data(#"[{"id":0,"rpm":3000,"min_rpm":1499,"max_rpm":4296,"target_rpm":4296,"mode":"manual","tach_readable":true}]"#.utf8)).map { $0.withRawMode(1) }
        #expect(manual[0].controlMode == .manual)
        #expect(FanBurst.Tier.strong.matchesReadback(manual))
        let fallback = try PhysicalFan.decode(idle)
        #expect(fallback.allSatisfy { $0.controlMode == .auto })
        let unknown = try PhysicalFan.decode(idle).map { $0.withRawMode(2) }
        #expect(unknown.allSatisfy { $0.controlMode == .unknown })
        #expect(!FanBurst.Tier.strong.canApply(to: unknown))
    }

    @Test func noAuthorizationUnderModuleVerification() async throws {
        guard ProcessInfo.processInfo.environment["MOLE_TEST_NO_AUTH"] == "1" else { return }
        let channel = PersistentFanChannel(engine: URL(fileURLWithPath: "/does-not-exist"))
        await #expect(throws: FanBurst.Failure.refused) { try await channel.apply(.boost(.strong)) }
    }
}
