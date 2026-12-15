import AppKit
import ResourceCore

/// Positive evidence only. No match is unknown, not a negative verdict.
struct AppListEvidence {
    enum Filter: String, CaseIterable { case all = "不限状态", running = "运行中", knownUpdate = "有已知更新" }

    struct Identity: Hashable {
        let path: String
        let bundleID: String

        init(path: String, bundleID: String) {
            self.path = URL(fileURLWithPath: path).standardizedFileURL.path
            self.bundleID = bundleID
        }

        init?(_ row: InstalledApp) {
            guard let id = row.bundle_id.text, !id.isEmpty, id != "unknown" else { return nil }
            self.init(path: row.path, bundleID: id)
        }
    }

    struct Updates {
        private var records: [Identity: LocalMASApp] = [:]

        mutating func record(_ outcome: AppStoreUpdateOutcome, selected: LocalMASApp?) {
            if case .updateAvailable(let local, _, _) = outcome {
                records[Identity(path: local.bundlePath, bundleID: local.bundleID)] = local
            } else if let selected {
                switch outcome {
                case .upToDate, .unavailable:
                    records[Identity(path: selected.bundlePath, bundleID: selected.bundleID)] = nil
                default: break
                }
            }
        }

        func validated(read: (URL) -> LocalMASApp?) -> Set<Identity> {
            Set(records.compactMap { key, cached in
                guard let current = read(URL(fileURLWithPath: key.path)), current == cached else { return nil }
                return key
            })
        }
    }

    static func matches(_ row: InstalledApp, filter: Filter, running: Set<Identity>, updates: Set<Identity>) -> Bool {
        guard filter != .all else { return true }
        guard let key = Identity(row) else { return false }
        return (filter == .running ? running : updates).contains(key)
    }

    @MainActor static func runningApplications() -> Set<Identity> {
        Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let path = app.bundleURL?.path, let id = app.bundleIdentifier else { return nil }
            return Identity(path: path, bundleID: id)
        })
    }
}
