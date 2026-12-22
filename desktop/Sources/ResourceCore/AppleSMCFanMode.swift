import Darwin
import Foundation
import IOKit

/// Read-only AppleSMC fan mode lookup. mactop's headless JSON collapses raw
/// mode 3 (System Mode) into "auto", so the UI and preflight need the raw byte
/// to tell ordinary auto (0) from macOS holding the fans (3). Never writes SMC.
enum AppleSMCFanModeReader {
    private static let kernelIndex: UInt32 = 2
    private static let readBytesCommand: UInt8 = 5
    private static let readKeyInfoCommand: UInt8 = 9
    private static let structureSize = 80

    static func readModes(for fanIDs: [Int]) -> [Int: Int] {
        guard !fanIDs.isEmpty, let connection = openConnection() else { return [:] }
        defer { IOServiceClose(connection) }
        var modes: [Int: Int] = [:]
        for id in fanIDs {
            guard let (key, info) = modeKey(for: id, connection: connection),
                  let bytes = readBytes(key, info: info, connection: connection),
                  let value = decodeMode(bytes, type: info.type) else { continue }
            modes[id] = value
        }
        return modes
    }

    private struct KeyInfo {
        let size: UInt32
        let type: UInt32
    }

    private static func openConnection() -> io_connect_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        return connection
    }

    private static func modeKey(for fanID: Int, connection: io_connect_t) -> (String, KeyInfo)? {
        // Apple Silicon M5+ uses lowercase "F<n>md"; M1-M4 use "F<n>Md".
        for format in ["F%dmd", "F%dMd"] {
            let key = String(format: format, fanID)
            if let info = keyInfo(for: key, connection: connection) { return (key, info) }
        }
        return nil
    }

    private static func keyInfo(for key: String, connection: io_connect_t) -> KeyInfo? {
        var input = [UInt8](repeating: 0, count: structureSize)
        writeUInt32(fourCC(key), at: 0, into: &input)
        input[42] = readKeyInfoCommand
        guard let output = call(connection: connection, input: input), output[40] == 0 else { return nil }
        let size = readUInt32(at: 28, from: output)
        let type = readUInt32(at: 32, from: output)
        guard (1...32).contains(Int(size)) else { return nil }
        return KeyInfo(size: size, type: type)
    }

    private static func readBytes(_ key: String, info: KeyInfo, connection: io_connect_t) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: structureSize)
        writeUInt32(fourCC(key), at: 0, into: &input)
        writeUInt32(info.size, at: 28, into: &input)
        input[42] = readBytesCommand
        guard let output = call(connection: connection, input: input), output[40] == 0 else { return nil }
        return Array(output[48..<(48 + Int(info.size))])
    }

    private static func decodeMode(_ bytes: [UInt8], type: UInt32) -> Int? {
        if type == fourCC("ui8 "), bytes.count >= 1 { return Int(bytes[0]) }
        if type == fourCC("flt "), bytes.count >= 4 {
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            return value.isFinite ? Int(value) : nil
        }
        return nil
    }

    private static func call(connection: io_connect_t, input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: structureSize)
        var outputSize = structureSize
        let result = input.withUnsafeBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                IOConnectCallStructMethod(
                    connection, kernelIndex, inputBytes.baseAddress, structureSize,
                    outputBytes.baseAddress, &outputSize
                )
            }
        }
        return result == KERN_SUCCESS ? output : nil
    }

    private static func fourCC(_ string: String) -> UInt32 {
        string.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func writeUInt32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
        withUnsafeBytes(of: value) { source in
            bytes.replaceSubrange(offset..<(offset + 4), with: source)
        }
    }

    private static func readUInt32(at offset: Int, from bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }
}
