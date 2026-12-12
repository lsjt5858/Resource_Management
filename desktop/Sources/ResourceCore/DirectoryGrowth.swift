import Foundation

/// Compares measured totals for the same reported directory path, not file identity
/// or reclaimable bytes. The current JSON does not include a volume/inode identity.
public enum DirectoryGrowth: Equatable, Sendable {
    case differentScope
    case unverified
    case unchanged
    case increased(bytes: UInt64)
    case decreased(bytes: UInt64)

    /// `earlier` and `later` are ordered by the caller; reports have no capture timestamp.
    public static func compare(earlier: DiskReport, later: DiskReport) -> Self {
        guard earlier.overview == false, later.overview == false,
              isExplicitDirectoryPath(earlier.path), isExplicitDirectoryPath(later.path),
              earlier.path.utf8.elementsEqual(later.path.utf8) else { return .differentScope }
        guard earlier.scan_status == "complete", later.scan_status == "complete",
              let before = UInt64(exactly: earlier.total_size), let after = UInt64(exactly: later.total_size)
        else { return .unverified }
        if after > before { return .increased(bytes: after - before) }
        if before > after { return .decreased(bytes: before - after) }
        return .unchanged
    }

    private static func isExplicitDirectoryPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0) &&
            path.split(separator: "/").allSatisfy { $0 != "." && $0 != ".." }
    }
}
