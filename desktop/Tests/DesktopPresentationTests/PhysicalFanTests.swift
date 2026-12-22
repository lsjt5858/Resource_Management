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
    @Test func transactionRestoresAndVerifiesEvenAfterPartialWrite() throws {
        // Run the production control flow as an ordinary user, replacing only the immutable
        // engine hash, root working directory and hold duration. Never call osascript or any hardware.
        let fm=FileManager.default
        let root=fm.temporaryDirectory.appendingPathComponent("fan-test-"+UUID().uuidString);try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let state=root.appendingPathComponent("state");let log=root.appendingPathComponent("log");let flag=root.appendingPathComponent("fail")
        let targetFile=root.appendingPathComponent("target")
        let high=root.appendingPathComponent("high")
        let rejectTarget=root.appendingPathComponent("reject-target")
        let rejectMode=root.appendingPathComponent("reject-mode")
        let rejectRestore=root.appendingPathComponent("reject-restore")
        let delayedMode=root.appendingPathComponent("delayed-mode")
        let delayCount=root.appendingPathComponent("delay-count")
        let fake=root.appendingPathComponent("mock");let mock="""
        #!/bin/sh
        test "$HOME" = "${0%/*}" || exit 89
        /bin/mkdir -p "$HOME/.mactop"
        printf 'test log\n' >>"$HOME/.mactop/mactop.log"
        mode=$(/bin/cat '\(state.path)')
        case "$1" in
        --fan-set)
            printf 'set %s\n' "$2" >>'\(log.path)'
            if test -e '\(rejectMode.path)'; then printf auto >'\(state.path)'; printf '[{"id":0,"mode":"auto","rpm":1800,"target_rpm":5000,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]\n'; exit 1; fi
            printf manual >'\(state.path)'
            if test "$2" = max; then printf 5000 >'\(targetFile.path)'; else printf 3600 >'\(targetFile.path)'; fi
            if test -e '\(delayedMode.path)'; then printf 2 >'\(delayCount.path)'; printf '[{"id":0,"mode":"auto","rpm":1800,"target_rpm":5000,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]\n'; exit 1; fi
            if test -e '\(rejectTarget.path)'; then printf '[{"id":0,"mode":"manual","rpm":1800,"target_rpm":1500,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]\n'; exit 1; fi
            test ! -e '\(flag.path)' ;;
        --fan-auto)
            printf 'reset\n' >>'\(log.path)'
            if test -e '\(rejectRestore.path)'; then exit 1; fi
            printf auto >'\(state.path)' ;;
        --fan-status)
            mode=$(/bin/cat '\(state.path)')
            if test -e '\(delayCount.path)'; then
                left=$(/bin/cat '\(delayCount.path)')
                if test "$left" -gt 0; then printf '%s' "$((left-1))" >'\(delayCount.path)'; mode=auto; fi
            fi
            rpm=1800
            if test "$mode" = manual; then
                target=$(/bin/cat '\(targetFile.path)' 2>/dev/null || printf 5000)
                if test -e '\(rejectTarget.path)'; then target=1500; fi
            else
                target=1900
                if test -e '\(high.path)'; then target=4900; fi
            fi
            printf '[{"id":0,"mode":"%s","rpm":%s,"target_rpm":%s,"tach_readable":true,"min_rpm":1500,"max_rpm":5000}]' "$mode" "$rpm" "$target";;
        *) exit 1;;
        esac
        """
        try Data(mock.utf8).write(to:fake);try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:fake.path)
        let sha=SHA256.hash(data:Data(mock.utf8)).map{String(format:"%02x",$0)}.joined()
        func run(_ tier: FanBurst.Tier) throws -> Int32 {
            let script = FanBurst.shell(.boost(tier)).replacingOccurrences(of: "/private/var/run", with: root.path)
                .replacingOccurrences(of: PhysicalFanEngine.digest, with: sha)
                .replacingOccurrences(of: "/bin/sleep \(FanBurst.seconds)", with: "/bin/sleep 0")
                .replacingOccurrences(of: "/bin/sleep 1", with: "/bin/sleep 0")
                .replacingOccurrences(of: "/bin/sleep 0.1", with: "/bin/sleep 0")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "test", fake.path]; try p.run(); p.waitUntilExit(); return p.terminationStatus
        }
        try Data("manual".utf8).write(to: state)
        #expect(try run(.strong) != 0)
        #expect(!fm.fileExists(atPath: log.path))
        try Data("auto".utf8).write(to: state)
        #expect(try run(.cooling) == 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == "set 60%\nreset\n")
        try Data().write(to: high)
        #expect(try run(.cooling) != 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == "set 60%\nreset\n")
        #expect(try run(.strong) == 0)
        try Data().write(to: flag)
        #expect(try run(.strong) == 75)
        #expect(try String(contentsOf: state, encoding: .utf8) == "auto")
        #expect(try String(contentsOf: log, encoding: .utf8) == "set 60%\nreset\nset max\nreset\nset max\nreset\n")
        try Data().write(to: rejectTarget)
        #expect(try run(.strong) == 78)
        #expect(try String(contentsOf: state, encoding: .utf8) == "auto")
        try fm.removeItem(at: rejectTarget)
        try Data().write(to: rejectMode)
        #expect(try run(.strong) == 80)
        #expect(try String(contentsOf: state, encoding: .utf8) == "auto")
        try fm.removeItem(at: rejectMode)
        try Data().write(to: delayedMode)
        #expect(try run(.strong) == 0)
        #expect(try String(contentsOf: state, encoding: .utf8) == "auto")
        try fm.removeItem(at: delayedMode)
        try Data().write(to: rejectRestore)
        #expect(try run(.strong) == 76)
        #expect(try String(contentsOf: state, encoding: .utf8) == "manual")
        #expect(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix("resourcefan.") && $0 != "resource-management-fan-burst" })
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
    @Test func systemModeIsDistinctAndBlocksBoostPreflight() throws {
        let idle = Data(#"[{"id":0,"rpm":0,"min_rpm":1499,"max_rpm":4296,"target_rpm":0,"mode":"auto","tach_readable":false},{"id":1,"rpm":0,"min_rpm":1499,"max_rpm":4744,"target_rpm":0,"mode":"auto","tach_readable":false}]"#.utf8)
        let system = try PhysicalFan.decode(idle).map { $0.withRawMode(3) }
        #expect(system.map(\.controlMode) == [.system, .system])
        #expect(!FanBurst.Tier.strong.canApply(to: system))
        #expect(!FanBurst.Tier.cooling.canApply(to: system))
        #expect(throws: FanBurst.Failure.systemMode) { try FanBurst.preflight(.boost(.strong), fans: system) }
        try FanBurst.preflight(.restore, fans: system)

        let auto = try PhysicalFan.decode(idle).map { $0.withRawMode(0) }
        #expect(auto.map(\.controlMode) == [.auto, .auto])
        #expect(FanBurst.Tier.strong.canApply(to: auto))
        try FanBurst.preflight(.boost(.strong), fans: auto)

        let manual = try PhysicalFan.decode(Data(#"[{"id":0,"rpm":3000,"min_rpm":1499,"max_rpm":4296,"target_rpm":4296,"mode":"manual","tach_readable":true}]"#.utf8)).map { $0.withRawMode(1) }
        #expect(manual[0].controlMode == .manual)
        #expect(FanBurst.Tier.strong.matchesReadback(manual))

        // Without the raw probe, mactop's string remains the fallback.
        let fallback = try PhysicalFan.decode(idle)
        #expect(fallback.allSatisfy { $0.controlMode == .auto })
        let unknown = try PhysicalFan.decode(idle).map { $0.withRawMode(2) }
        #expect(unknown.allSatisfy { $0.controlMode == .unknown })
        #expect(!FanBurst.Tier.strong.canApply(to: unknown))
    }
    @Test func noAuthorizationUnderModuleVerification() async throws {
        guard ProcessInfo.processInfo.environment["MOLE_TEST_NO_AUTH"] == "1" else { return }
        await #expect(throws:(any Error).self) { try await FanBurst.run(.boost(.strong),engine:URL(fileURLWithPath:"/does-not-exist")) }
    }
}
