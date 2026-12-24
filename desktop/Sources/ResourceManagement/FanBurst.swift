import Foundation
import ResourceCore

/// One administrator prompt per app run. A root-owned, session-scoped broker keeps the
/// verified fan engine alive and accepts only cooling/strong/auto/quit commands from the
/// private session directory. It holds the selected tier until asked to restore, and
/// restores automatic mode when the owning app exits. No daemon or sudoers rule is installed.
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

        init(code: Int) {
            switch code {
            case 73: self = .busy
            case 74: self = .preflight
            case 75: self = .writeFailed
            case 76: self = .restoreNotConfirmed
            case 78: self = .targetNotConfirmed
            case 79: self = .interrupted
            case 80: self = .modeNotConfirmed
            case 70, 72: self = .staging
            default: self = .unconfirmed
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
                // macOS 也把自动调节的风扇标成 System Mode（原始模式 3）；它仍可被
                // 手动档接管，不再作为阻止条件。真正写入前由 root broker 再核验。
                guard fan.controlMode == .auto || fan.controlMode == .system,
                      let rpm = targetRPM(for: fan) else { return false }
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

    /// Controls stay usable while another tier is already running. An already verified
    /// manual session can switch directly; entering manual mode from Auto still needs
    /// the conservative per-fan preflight.
    static func selectable(_ tier: Tier, fans: [PhysicalFan], activeTier: Tier?, busy: Bool) -> Bool {
        guard !busy else { return false }
        if let activeTier { return tier != activeTier && activeTier.matchesReadback(fans) }
        return tier.canApply(to: fans)
    }

    static func canReturnToAuto(fans: [PhysicalFan], busy: Bool, needsRestoreCheck: Bool = false) -> Bool {
        guard !busy else { return false }
        return fans.contains { $0.controlMode == .manual } || needsRestoreCheck
    }

    static func preflight(_ request: Request, fans: [PhysicalFan]) throws {
        guard case .boost(let tier) = request else { return }
        guard tier.canApply(to: fans) else { throw Failure.preflight }
    }

    static var authorizationAllowed: Bool {
        ProcessInfo.processInfo.environment["MOLE_TEST_NO_AUTH"] != "1"
            && ProcessInfo.processInfo.environment["MOLE_TEST_MODE"] != "1"
    }

    static func action(for request: Request) -> String {
        switch request {
        case .boost(.cooling): "cooling"
        case .boost(.strong): "strong"
        case .restore: "auto"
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

    /// The root shell reads command files from the per-run directory owned by the invoking
    /// user, validates every argument as a fixed token, and never interpolates command data
    /// into shell code. Engine output goes to the private root work directory only.
    static func sessionShell() -> String {
        #"""
        set -eu
        umask 077
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C LANG=C
        cd /
        [ "$#" -ge 3 ] || exit 70
        dir="$2"
        apppid="$3"
        case "$apppid" in ''|*[!0-9]*) exit 70;; esac
        [ -d "$dir" ] && [ ! -L "$dir" ] || exit 70
        owner=$(/usr/bin/stat -f %u "$dir") || exit 70
        [ "$owner" -gt 0 ] || exit 70
        work=$(/usr/bin/mktemp -d /private/var/run/resourcefan.XXXXXXXX) || exit 70
        bin="$work/engine"
        export HOME="$work"
        lock=/private/var/run/resource-management-fan-burst
        dirty=0; locked=0; count=0; current_strong=0; current_tier=cooling
        rows=""
        value_of() {
            before=$1
            tmp=${before#*\"$2\":}
            [ "$tmp" != "$before" ] || { val=""; return 1; }
            val=${tmp%%,*}
            val=${val%%\}*}
            val=${val# }; val=${val% }
            val=${val#\"}; val=${val%\"}
            [ -n "$val" ] && [ "$val" != null ]
        }
        parse_status() {
            rows=""; rest=$1; n=0
            while :; do
                case "$rest" in *'{'*) rest=${rest#*\{} ;; *) break ;; esac
                case "$rest" in *'}'*) obj=${rest%%\}}; rest=${rest#*\}} ;; *) break ;; esac
                value_of "$obj" id || return 1; ridx=$val
                value_of "$obj" mode || return 1; rmode=$val
                value_of "$obj" rpm || return 1; rrpm=$val
                value_of "$obj" target_rpm || return 1; rtarget=$val
                value_of "$obj" min_rpm || return 1; rmin=$val
                value_of "$obj" max_rpm || return 1; rmax=$val
                value_of "$obj" tach_readable || return 1; rtach=$val
                rows="${rows}${ridx}|${rmode}|${rrpm}|${rtarget}|${rmin}|${rmax}|${rtach}|;"
                n=$((n+1)); [ "$n" -le 16 ] || return 1
            done
            [ "$n" -gt 0 ]
        }
        read_status() {
            data=$("$bin" --fan-status) || return 1
            parse_status "$data"
        }
        field() {
            want=$1; key=$2; recs=$rows
            while [ -n "$recs" ]; do
                rec=${recs%%;*}; recs=${recs#*;}
                ridx=${rec%%|*}
                if [ "$ridx" = "$want" ]; then
                    rem=${rec#*|}
                    case "$key" in
                        id) val=$ridx ;;
                        mode) val=${rem%%|*} ;;
                        rpm) rem=${rem#*|}; val=${rem%%|*} ;;
                        target_rpm) rem=${rem#*|}; rem=${rem#*|}; val=${rem%%|*} ;;
                        min_rpm) rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; val=${rem%%|*} ;;
                        max_rpm) rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; val=${rem%%|*} ;;
                        tach_readable) rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; rem=${rem#*|}; val=${rem%%|*} ;;
                        *) val=""; return 1 ;;
                    esac
                    [ -n "$val" ] && return 0 || return 1
                fi
            done
            val=""; return 1
        }
        automatic() {
            read_status || return 1
            i=0
            while [ "$i" -lt "$n" ]; do
                field "$i" mode || return 1
                [ "$val" = auto ] || [ "$val" = system ] || return 1
                i=$((i+1))
            done
            return 0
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
            /bin/rm -f "$bin" "$work/.mactop/mactop.log" "$work/reply.tmp" || :
            if [ -d "$work/.mactop" ]; then /bin/rmdir "$work/.mactop" || :; fi
            /bin/rmdir "$work" || :
            exit "$rc"
        }
        trap finish EXIT
        trap 'exit 79' HUP INT TERM
        reply() {
            file="$work/reply.tmp"
            printf '%s %s\n' "$1" "$2" > "$file" || return 1
            if [ "$owner" -ne 0 ]; then /usr/sbin/chown "$owner" "$file" || return 1; fi
            /bin/chmod 600 "$file" || return 1
            /bin/mv -f "$file" "$dir/response" || return 1
        }
        manual_ready() {
            read_status || return 1
            j=0
            while [ "$j" -lt "$n" ]; do
                field "$j" mode || return 1
                [ "$val" = manual ] || return 1
                field "$j" min_rpm || return 1; min=$val
                field "$j" max_rpm || return 1; max=$val
                field "$j" target_rpm || return 1; target=$val
                if [ "$current_strong" = 1 ]; then expected=$max; else expected=$((min + ((max - min) * COOLING_PERCENT + 50) / 100)); fi
                diff=$((target - expected)); [ "$diff" -lt 0 ] && diff=$((-diff))
                [ "$diff" -le 25 ] || return 1
                j=$((j+1))
            done
            [ "$j" -eq "$n" ] && { [ "$count" -eq 0 ] || [ "$j" -eq "$count" ]; }
        }
        apply_tier() {
            tier=$1
            if [ "$tier" = strong ]; then setting=max; current_strong=1; else setting=COOLING_PERCENT%; current_strong=0; fi
            current_tier=$tier
            was_auto=0
            if automatic; then was_auto=1; else read_status || return 74; fi
            count=$n
            i=0
            while [ "$i" -lt "$count" ]; do
                field "$i" max_rpm || return 74; max=$val
                field "$i" min_rpm || return 74; min=$val
                [ "$max" -gt 0 ] && [ "$max" -le 30000 ] && [ "$min" -ge 0 ] && [ "$max" -ge "$min" ] || return 74
                if [ "$was_auto" = 1 ] && [ "$tier" = cooling ]; then
                    field "$i" tach_readable || return 74
                    [ "$val" = true ] || return 74
                    field "$i" rpm || return 74; rpm=$val
                    field "$i" target_rpm || return 74; target=$val
                    [ "$rpm" -ge 0 ] && [ "$target" -ge 0 ] || return 74
                    candidate=$((min + ((max - min) * COOLING_PERCENT + 50) / 100))
                    [ "$candidate" -gt "$rpm" ] && [ "$candidate" -gt "$target" ] || return 74
                fi
                i=$((i+1))
            done
            dirty=1
            if applied=$("$bin" --fan-set "$setting"); then
                :
            else
                parse_status "$applied" || return 75
                field 0 id || return 75
            fi
            ready=0
            i=0
            while [ "$i" -lt 10 ]; do
                if manual_ready; then ready=1; break; fi
                /bin/sleep 0.1
                i=$((i+1))
            done
            if [ "$ready" != 1 ]; then
                read_status || return 80
                i=0
                while [ "$i" -lt "$n" ]; do
                    field "$i" mode || return 80
                    [ "$val" = manual ] || return 80
                    i=$((i+1))
                done
                return 78
            fi
            return 0
        }
        /bin/dd if="$1" of="$bin" bs=65536 2>/dev/null || exit 72
        got=$(/usr/bin/shasum -a 256 "$bin") || exit 72
        [ "${got%% *}" = "DIGEST" ] || exit 72
        /bin/chmod 500 "$bin" || exit 72
        /bin/mkdir "$lock" || exit 73
        locked=1
        /bin/rm -f "$dir/response"
        if [ "$owner" -ne 0 ]; then : > "$dir/response"; /usr/sbin/chown "$owner" "$dir/response" && /bin/chmod 600 "$dir/response" || exit 70; fi
        lastid=""
        while /bin/kill -0 "$apppid" 2>/dev/null; do
            if [ -f "$dir/command" ] && [ ! -L "$dir/command" ]; then
                line=$(/bin/cat "$dir/command" 2>/dev/null || :)
                req=${line%% *}
                action=${line#* }
                action=${action%% *}
                if [ -n "$req" ] && [ "$req" != "$lastid" ]; then
                    case "$req" in ''|*[!0-9]*) : ;; *)
                        lastid=$req
                        case "$action" in
                            cooling|strong)
                                if apply_tier "$action"; then
                                    reply "$req" OK || exit 77
                                else
                                    code=$?
                                    if reset; then dirty=0; else reply "$req" "ERR:76" || :; exit 76; fi
                                    reply "$req" "ERR:$code" || exit 77
                                fi
                                ;;
                            auto)
                                if reset; then
                                    dirty=0
                                    reply "$req" OK || exit 77
                                else
                                    reply "$req" "ERR:76" || :
                                    exit 76
                                fi
                                ;;
                            quit)
                                reply "$req" OK || :
                                exit 0
                                ;;
                            *) reply "$req" "ERR:74" || exit 77;;
                        esac
                    ;; esac
                fi
            fi
            /bin/sleep 0.2
        done
        exit 0
        """#.replacingOccurrences(of: "DIGEST", with: PhysicalFanEngine.digest)
            .replacingOccurrences(of: "COOLING_PERCENT", with: String(Tier.coolingPercent))
    }

    // Preserve the actual shell status: osascript itself otherwise returns 1 for any error.
    // Extra argv entries after the engine path are quoted arguments to the fan shell.
    static let appleScript = #"""
    on run argv
        set shellText to item 1 of argv
        set launchCommand to "/bin/sh -c " & quoted form of shellText & " fan-action " & quoted form of (item 2 of argv)
        if (count of argv) > 2 then
            repeat with indexValue from 3 to (count of argv)
                set launchCommand to launchCommand & " " & quoted form of (item indexValue of argv)
            end repeat
        end if
        set cmd to launchCommand & " >/dev/null 2>&1; /usr/bin/printf 'RM_FAN_RESULT:%s' \"$?\""
        try
            return do shell script cmd with administrator privileges
        on error number n
            return "RM_FAN_AUTH:" & (n as text)
        end try
    end run
    """#
}

/// Owns one administrator-authorized osascript process and its private exchange files.
/// The first command may block on the system password dialog; subsequent commands only
/// exchange small request/response lines with the already-running broker.
@MainActor final class PersistentFanChannel {
    private let engine: URL
    private var process: Process?
    private var directory: URL?
    private var sequence = 0

    init(engine: URL) { self.engine = engine }
    var isAlive: Bool { process?.isRunning == true }

    func apply(_ request: FanBurst.Request) async throws {
        guard FanBurst.authorizationAllowed else { throw FanBurst.Failure.refused }
        try startIfNeeded()
        guard let process, let directory, process.isRunning else {
            discard()
            throw FanBurst.Failure.authorizationFailed
        }
        sequence += 1
        let requestID = sequence
        let command = Data("\(requestID) \(FanBurst.action(for: request))\n".utf8)
        do {
            try command.write(to: directory.appendingPathComponent("command"), options: .atomic)
        } catch { throw FanBurst.Failure.staging }

        let timeout: Duration = requestID == 1 ? .seconds(180) : .seconds(25)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let response = response(in: directory, expecting: requestID) {
                return try decode(response)
            }
            if !process.isRunning {
                let receipt = (try? String(contentsOf: directory.appendingPathComponent("receipt"), encoding: .utf8)) ?? ""
                let failure: FanBurst.Failure
                do { try FanBurst.Failure.decode(receipt); failure = .unconfirmed }
                catch let error as FanBurst.Failure { failure = error }
                catch { failure = .unconfirmed }
                discard()
                throw failure
            }
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { throw FanBurst.Failure.interrupted }
        }
        throw FanBurst.Failure.unconfirmed
    }

    func discardIfDead() {
        if process?.isRunning != true { discard() }
    }

    private func startIfNeeded() throws {
        if let process, process.isRunning { return }
        discard()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("resource-fan-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in ["command", "response", "receipt"] {
                let file = dir.appendingPathComponent(name)
                guard fm.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                    throw FanBurst.Failure.staging
                }
            }
            let receipt = try FileHandle(forWritingTo: dir.appendingPathComponent("receipt"))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", FanBurst.appleScript, FanBurst.sessionShell(), engine.path, dir.path,
                           String(ProcessInfo.processInfo.processIdentifier)]
            p.standardOutput = receipt
            p.standardError = FileHandle.nullDevice
            do { try p.run() }
            catch {
                try? receipt.close()
                try? fm.removeItem(at: dir)
                throw FanBurst.Failure.authorizationFailed
            }
            try? receipt.close()
            process = p
            directory = dir
        } catch let failure as FanBurst.Failure {
            try? fm.removeItem(at: dir)
            throw failure
        } catch {
            try? fm.removeItem(at: dir)
            throw FanBurst.Failure.staging
        }
    }

    private func response(in dir: URL, expecting id: Int) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("response"), encoding: .utf8) else { return nil }
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        guard fields.count == 2, fields[0] == String(id) else { return nil }
        return String(fields[1])
    }

    private func decode(_ response: String) throws {
        if response == "OK" { return }
        if response.hasPrefix("ERR:"), let code = Int(response.dropFirst(4)) {
            throw FanBurst.Failure(code: code)
        }
        throw FanBurst.Failure.unconfirmed
    }

    private func discard() {
        if let directory {
            // Only remove files after the owning process has exited; a live broker may still read them.
            if process?.isRunning != true { try? FileManager.default.removeItem(at: directory) }
        }
        process = nil
        directory = nil
        sequence = 0
    }
}
