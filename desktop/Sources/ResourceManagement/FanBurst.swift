import Foundation
import ResourceCore

/// No daemon, root install, sudoers change, or privileged executable in a user-writable path.
/// AppleScript receives the source pathname as argv; shell data is always quoted. The privileged
/// transaction validates a private, root-owned COPY against a compile-time digest before running it.
enum FanBurst {
    enum Failure: Error, Equatable {
        case unavailable, refused, authorizationCancelled, authorizationFailed
        case staging, busy, preflight, systemMode, writeFailed, modeNotConfirmed, targetNotConfirmed
        case interrupted, restoreNotConfirmed, unconfirmed

        var detail: String {
            switch self {
            case .unavailable: "随包风扇组件无法读取或完整性校验未通过。"
            case .refused: "此运行环境不允许请求风扇控制授权。"
            case .authorizationCancelled: "已取消管理员授权，未调整风扇。"
            case .authorizationFailed: "系统未能完成管理员授权或启动控制命令。"
            case .staging: "授权后无法准备或校验风扇组件，未调整风扇。"
            case .busy: "另一项风扇操作尚未结束，未调整风扇。"
            case .preflight: "风扇当前档位、硬件限值或转速未通过预检，未调整风扇。"
            case .systemMode: "风扇由 macOS 系统接管（系统模式），未调整风扇；请稍后重试。"
            case .writeFailed: "风扇组件未能确认写入；已回读确认恢复系统自动。"
            case .modeNotConfirmed: "写入后风扇未进入手动档，可能由系统接管；已确认恢复系统自动。"
            case .targetNotConfirmed: "写入后未回读到请求的目标转速；已确认恢复系统自动。"
            case .interrupted: "风扇操作中断。"
            case .restoreNotConfirmed: "未能确认恢复系统自动，请检查实时档位。"
            case .unconfirmed: "未收到完整的控制结果，请检查实时档位。"
            }
        }

        static func decode(_ response: String) throws {
            let result = response.trimmingCharacters(in: .whitespacesAndNewlines)
            switch result {
            case "RM_FAN_RESULT:0": return
            case "RM_FAN_AUTH:-128": throw authorizationCancelled
            case "RM_FAN_AUTH:-60005", "RM_FAN_AUTH:-60006": throw authorizationFailed
            case "RM_FAN_RESULT:70", "RM_FAN_RESULT:72": throw staging
            case "RM_FAN_RESULT:73": throw busy
            case "RM_FAN_RESULT:74": throw preflight
            case "RM_FAN_RESULT:75": throw writeFailed
            case "RM_FAN_RESULT:76": throw restoreNotConfirmed
            case "RM_FAN_RESULT:78": throw targetNotConfirmed
            case "RM_FAN_RESULT:79": throw interrupted
            case "RM_FAN_RESULT:80": throw modeNotConfirmed
            default: throw unconfirmed
            }
        }
    }
    enum Tier: String, CaseIterable, Identifiable, Sendable {
        case cooling, strong
        var id: String { rawValue }
        var title: String { self == .cooling ? "降温" : "强冷" }
        var setting: String { self == .cooling ? "\(Self.coolingPercent)%" : "max" }
        static let coolingPercent = 60
        func targetRPM(for fan: PhysicalFan) -> Int? {
            guard fan.minimum >= 0, fan.maximum > 0, fan.maximum <= 30_000, fan.maximum >= fan.minimum else { return nil }
            if self == .strong { return fan.maximum }
            return fan.minimum + ((fan.maximum - fan.minimum) * Self.coolingPercent + 50) / 100
        }
        func canApply(to fans: [PhysicalFan]) -> Bool {
            !fans.isEmpty && fans.allSatisfy { fan in
                guard fan.controlMode == .auto, let rpm = targetRPM(for: fan) else { return false }
                guard self == .cooling else { return true }
                guard let measured = fan.measuredRPM, fan.target >= 0 else { return false }
                return rpm > max(measured, fan.target)
            }
        }
        func matchesReadback(_ fans: [PhysicalFan]) -> Bool {
            !fans.isEmpty && fans.allSatisfy { fan in
                guard fan.controlMode == .manual, let rpm = targetRPM(for: fan), (0...30_000).contains(fan.target) else { return false }
                return abs(fan.target - rpm) <= 25
            }
        }
    }
    enum Request: Sendable { case boost(Tier), restore }
    static let seconds = 15
    static func preflight(_ request: Request, fans: [PhysicalFan]) throws {
        guard case .boost(let tier) = request else { return }
        guard tier.canApply(to: fans) else {
            throw fans.contains { $0.controlMode == .system } ? Failure.systemMode : Failure.preflight
        }
    }
    static func locate() -> URL? {
        #if arch(arm64)
        let b = "ResourceManagement_ResourceManagement.bundle"
        let bases = [Bundle.main.resourceURL, Bundle.main.executableURL?.deletingLastPathComponent(), Bundle.main.bundleURL, Bundle.main.bundleURL.deletingLastPathComponent()]
        return bases.compactMap { $0 }.map { $0.appendingPathComponent(b + "/FanEngine/mactop") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        #else
        return nil
        #endif
    }
    static func shell(_ request: Request) -> String {
        // /var/run is root-controlled, not /usr/local or an app-controlled folder.
        let common = #"""
        set -eu
        umask 077
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C LANG=C
        cd /
        work=$(/usr/bin/mktemp -d /private/var/run/resourcefan.XXXXXXXX) || exit 70
        bin="$work/engine"
        # The engine initializes a log before processing its flags. Keep it in the private transaction.
        export HOME="$work"
        lock=/private/var/run/resource-management-fan-burst
        dirty=0; locked=0; count=0
        # Check every expected fan. An empty JSON array is never evidence of restoration.
        field() { printf '%s' "$data" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
        automatic() {
            data=$("$bin" --fan-status) || return 1
            n=0
            while field "$n.id" >/dev/null; do
                mode=$(field "$n.mode")
                [ "$mode" = auto ] || [ "$mode" = system ] || return 1
                n=$((n+1)); [ "$n" -le 16 ] || return 1
            done
            [ "$n" -gt 0 ] && { [ "$count" -eq 0 ] || [ "$n" -eq "$count" ]; }
        }
        reset() {
            for pass in 1 2 3; do
                if "$bin" --fan-auto >/dev/null && automatic; then return 0; fi
                /bin/sleep 1
            done
            return 1
        }
        finish() {
            rc=$?; trap - EXIT; trap '' HUP INT TERM
            if [ "$dirty" = 1 ]; then reset || rc=76; fi
            if [ "$locked" = 1 ]; then /bin/rmdir "$lock" || { [ "$rc" -ne 0 ] || rc=77; }; fi
            /bin/rm -f "$bin" "$work/.mactop/mactop.log" || :
            if [ -d "$work/.mactop" ]; then /bin/rmdir "$work/.mactop" || :; fi
            /bin/rmdir "$work" || :
            exit "$rc"
        }
        trap finish EXIT
        trap 'exit 79' HUP INT TERM
        # Stage only ordinary executable bytes, never attributes, ACLs or resource forks.
        /bin/dd if="$1" of="$bin" bs=65536 2>/dev/null || exit 72
        got=$(/usr/bin/shasum -a 256 "$bin") || exit 72
        [ "${got%% *}" = "DIGEST" ] || exit 72
        /bin/chmod 500 "$bin" || exit 72
        """#.replacingOccurrences(of: "DIGEST", with: PhysicalFanEngine.digest)
        switch request {
        case .restore: return common + "\n/bin/mkdir \"$lock\" || exit 73\nlocked=1\nreset || exit 76\n"
        case .boost(let tier): return common + "\n" + #"""
        /bin/mkdir "$lock" || exit 73
        locked=1
        automatic || exit 74
        count=$n
        i=0
        while [ "$i" -lt "$count" ]; do
            # Idle hardware can expose valid limits before tachometry is available.
            max=$(field "$i.max_rpm"); min=$(field "$i.min_rpm")
            [ "$max" -gt 0 ] && [ "$max" -le 30000 ] && [ "$min" -ge 0 ] && [ "$max" -ge "$min" ] || exit 74
            if [ 'SETTING' != max ]; then
                [ "$(field "$i.tach_readable")" = true ] || exit 74
                rpm=$(field "$i.rpm"); target=$(field "$i.target_rpm")
                [ "$rpm" -ge 0 ] && [ "$target" -ge 0 ] || exit 74
                candidate=$((min + ((max - min) * COOLING_PERCENT + 50) / 100))
                [ "$candidate" -gt "$rpm" ] && [ "$candidate" -gt "$target" ] || exit 74
            fi
            i=$((i+1))
        done
        dirty=1
        manual_ready() {
            data=$("$bin" --fan-status) || return 1
            n=0
            while field "$n.id" >/dev/null; do
                [ "$(field "$n.mode")" = manual ] || return 1
                min=$(field "$n.min_rpm"); max=$(field "$n.max_rpm"); target=$(field "$n.target_rpm")
                if [ "STRONG_FLAG" = 1 ]; then expected=$max; else expected=$((min + ((max - min) * COOLING_PERCENT + 50) / 100)); fi
                diff=$((target - expected)); [ "$diff" -lt 0 ] && diff=$((-diff))
                [ "$diff" -le 25 ] || return 1
                n=$((n+1)); [ "$n" -le 16 ] || return 1
            done
            [ "$n" -gt 0 ] && { [ "$count" -eq 0 ] || [ "$n" -eq "$count" ]; }
        }
        # The fixed engine emits JSON on write readback, not when the write call fails.
        if applied=$("$bin" --fan-set 'SETTING'); then
            :
        else
            data=$applied
            field '0.id' >/dev/null || exit 75
        fi
        # SMC mode writes can take a few hundred milliseconds to become visible; mactop
        # verifies immediately and may exit 1 before manual mode propagates. Wait for
        # the hardware readback instead of treating that early check as a failed write.
        ready=0
        i=0
        while [ "$i" -lt 30 ]; do
            if manual_ready; then ready=1; break; fi
            /bin/sleep 0.1
            i=$((i+1))
        done
        if [ "$ready" != 1 ]; then
            data=$("$bin" --fan-status) || exit 80
            i=0
            while field "$i.id" >/dev/null; do
                [ "$(field "$i.mode")" = manual ] || exit 80
                i=$((i+1)); [ "$i" -le 16 ] || exit 80
            done
            exit 78
        fi
        # Entire time limit and cleanup live in this transaction, not a UI timer.
        /bin/sleep DURATION
        """#.replacingOccurrences(of: "DURATION", with: String(seconds))
            .replacingOccurrences(of: "SETTING", with: tier.setting)
            .replacingOccurrences(of: "COOLING_PERCENT", with: String(Tier.coolingPercent))
            .replacingOccurrences(of: "STRONG_FLAG", with: tier == .strong ? "1" : "0") + "\n"
        }
    }
    // Preserve the actual shell status: osascript itself otherwise returns 1 for any error.
    // Keep arbitrary child output out of the receipt and do not persist passwords or diagnostics.
    static let appleScript = #"""
    on run argv
        set cmd to "/bin/sh -c " & quoted form of (item 1 of argv) & " fan-action " & quoted form of (item 2 of argv) & " >/dev/null 2>&1; /usr/bin/printf 'RM_FAN_RESULT:%s' \"$?\""
        try
            return do shell script cmd with administrator privileges
        on error number n
            return "RM_FAN_AUTH:" & (n as text)
        end try
    end run
    """#

    static func run(_ request: Request, engine: URL) async throws {
        guard ProcessInfo.processInfo.environment["MOLE_TEST_NO_AUTH"] != "1",
              ProcessInfo.processInfo.environment["MOLE_TEST_MODE"] != "1" else { throw Failure.refused }
        try await Task.detached(priority: .userInitiated) {
            guard (try? PhysicalFanEngine.verified(engine)) == true else { throw Failure.unavailable }
            if case .boost = request {
                let fans: [PhysicalFan]
                do { fans = try await PhysicalFanEngine.sample(engine) } catch { throw Failure.preflight }
                try preflight(request, fans: fans)
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", appleScript, shell(request), engine.path]
            let output = Pipe()
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            try p.run()
            // The shell wrapper emits only a fixed receipt. Drain before waiting for the child.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0, data.count <= 64 else { throw Failure.unconfirmed }
            try Failure.decode(String(decoding: data, as: UTF8.self))
        }.value
    }
}
