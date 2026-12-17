import Darwin
import Foundation

/// F139: read direct command symlinks only. Missing executable inside an existing app,
/// a moved app, and an unresolvable link are not evidence that software was uninstalled.
public enum AppCommandAudit {
    public struct Finding: Identifiable, Equatable, Sendable {
        public let id: String   // link path
        public let target: String
        public let bundle: String
    }
    public struct Report: Sendable {
        public var findings: [Finding] = []
        public var incomplete: [String] = []
        public var checked: [String] = []
    }
    public static func local() throws -> Report {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return try inspect(bins: ["/usr/local/bin", "/opt/homebrew/bin", home + "/.local/bin", home + "/bin"],
                           apps: ["/Applications", home + "/Applications"])
    }
    static func inspect(bins: [String], apps: [String], limit: Int = 16000) throws -> Report {
        var report = Report(), remaining = limit
        let deadline = ContinuousClock.now + .seconds(4)
        for bin in bins {
            try Task.checkCancellation()
            let fd = open(bin, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { if errno != ENOENT { report.incomplete.append(bin) }; continue }
            guard let stream = fdopendir(fd) else { close(fd); report.incomplete.append(bin); continue }
            defer { closedir(stream) }
            report.checked.append(bin)
            var uncertain = false
            while true {
                try Task.checkCancellation()
                guard remaining > 0, ContinuousClock.now < deadline else { uncertain = true; break }
                errno = 0
                guard let ent = readdir(stream) else { if errno != 0 { uncertain = true }; break }
                let name = withUnsafePointer(to: &ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(validatingCString: $0) }
                }
                guard let name else { uncertain = true; continue }
                if name == "." || name == ".." { continue }; remaining -= 1
                var entry = stat()
                guard fstatat(fd, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else { uncertain = true; continue }
                guard entry.st_mode & S_IFMT == S_IFLNK else { continue }
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                let n = readlinkat(fd, name, &buffer, Int(PATH_MAX))
                guard n > 0, n < Int(PATH_MAX), let dest = String(bytes: buffer.prefix(n).map { UInt8(bitPattern: $0) }, encoding: .utf8) else { uncertain = true; continue }
                // Only leading '..' in a relative link can be folded safely; never
                // collapse a possible symlink/.. in an arbitrary target path.
                var parts = dest.split(separator: "/").map(String.init)
                var base = URL(fileURLWithPath: dest.hasPrefix("/") ? "/" : bin).resolvingSymlinksInPath()
                while let first = parts.first, first == "." || first == ".." {
                    if first == ".." { base.deleteLastPathComponent() }; parts.removeFirst()
                }
                guard !parts.contains(".."), !parts.contains(".") else { continue }
                let path = parts.reduce(base) { $0.appendingPathComponent($1) }.path
                guard let parent = apps.first(where: { path.hasPrefix($0 + "/") }) else { continue }
                let inside = path.dropFirst(parent.count + 1).split(separator: "/")
                guard inside.count >= 3, inside[0].hasSuffix(".app"), inside[1] == "Contents" else { continue }
                let bundle = parent + "/" + inside[0]
                // Verify the parent is accessible. ENOENT at the app component,
                // not a denied parent or a dangling bundle symlink, is required.
                let appFD = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard appFD >= 0 else { uncertain = true; continue }
                let absent = fstatat(appFD, String(inside[0]), &entry, AT_SYMLINK_NOFOLLOW) != 0
                let err = errno; close(appFD)
                guard absent else { continue }; guard err == ENOENT else { uncertain = true; continue }
                guard fstatat(fd, name, &entry, 0) != 0, errno == ENOENT else { continue }
                report.findings.append(.init(id: bin + "/" + name, target: path, bundle: bundle))
            }
            if uncertain { report.incomplete.append(bin) }
        }
        report.findings.sort { $0.id < $1.id }; return report
    }
}
