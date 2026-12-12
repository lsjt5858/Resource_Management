import Darwin
import Foundation

/// 读取用户主动选择的单个 `.app`，作为更新检测的本机范围提示。
///
/// 只读 `Contents/Info.plist` 中的 Bundle ID 与营销版本，以及包内
/// `Contents/_MASReceipt/receipt` 是否为常规文件。不校验代码签名、不读取
/// 收据内容、不联系任何商店服务。收据存在与否都**不是**硬门槛：没有收据时
/// 仍只对照同 ID 的中国区商店版本，不据此判定本机安装渠道或可升级性。
public enum AppStoreUpdateBundleReader {
    /// MAS 收据在应用包内的固定相对路径。
    public static let receiptRelativePath = "_MASReceipt/receipt"
    /// Info.plist 读取上限（字节），避免异常大包被整体读入。
    private static let maxPlistBytes = 256 * 1024

    public static func read(at url: URL) -> Result<LocalMASApp, AppStoreUpdateUnavailable> {
        let bundle = url.standardizedFileURL
        guard url.isFileURL else { return .failure(.invalidBundle) }
        let root = openDirectory(at: AT_FDCWD, name: bundle.path)
        guard root >= 0 else { return .failure(.invalidBundle) }
        defer { Darwin.close(root) }
        let contents = openDirectory(at: root, name: "Contents")
        guard contents >= 0 else { return .failure(.invalidBundle) }
        defer { Darwin.close(contents) }
        guard let plistData = readRegularFile(in: contents, name: "Info.plist", cap: maxPlistBytes) else {
            return .failure(.invalidBundle)
        }
        guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData, options: [], format: nil),
            let info = plist as? [String: Any]
        else { return .failure(.invalidBundle) }

        guard let bundleID = (info["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !bundleID.isEmpty
        else { return .failure(.missingBundleID) }
        guard let version = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty
        else { return .failure(.missingVersion) }

        let receiptPresent = hasReceipt(in: contents)

        return .success(LocalMASApp(
            bundlePath: bundle.path,
            bundleID: bundleID,
            marketingVersion: version,
            masReceiptPresent: receiptPresent
        ))
    }

    /// Pin each bundle-internal directory without following a symlink.
    private static func openDirectory(at parent: Int32, name: String) -> Int32 {
        Darwin.openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    }

    private static func hasReceipt(in contents: Int32) -> Bool {
        let directory = openDirectory(at: contents, name: "_MASReceipt")
        guard directory >= 0 else { return false }
        defer { Darwin.close(directory) }
        var info = stat()
        return Darwin.fstatat(directory, "receipt", &info, AT_SYMLINK_NOFOLLOW) == 0
            && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func readRegularFile(in parent: Int32, name: String, cap: Int) -> Data? {
        let fd = Darwin.openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard info.st_size <= cap else { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if bytesRead == 0 { break }
            data.append(contentsOf: buffer[0..<bytesRead])
            guard data.count <= cap else { return nil }
        }
        return data
    }
}
