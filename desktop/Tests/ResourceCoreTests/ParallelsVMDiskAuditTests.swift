import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F010 · Parallels 虚拟磁盘只读盘点。只在临时夹具目录中运行，
// 不访问真实 HOME、Parallels 目录，不调用 prl_disk_tool，也不回收或删除任何内容。

private func pvRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("parallels-audit-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func pvDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func pvAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return pvAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { pvAllStrings($0.value) }
    default:
        return []
    }
}

@Test func parallelsVMDiskAuditFindsDefaultVMsAndMeasuresDiskSizes() throws {
    let fm = FileManager.default
    let root = try pvRoot("basic")
    let outside = try pvRoot("outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let windowsHDD = try pvDirectory(root, "Parallels/Windows 11.pvm/Windows 11.hdd")
    try Data(repeating: 1, count: 100).write(to: windowsHDD.appendingPathComponent("a.bin"))
    let windowsSub = try pvDirectory(root, "Parallels/Windows 11.pvm/Windows 11.hdd/sub")
    try Data(repeating: 2, count: 200).write(to: windowsSub.appendingPathComponent("b.bin"))

    let linuxHDD = root.appendingPathComponent("Parallels/Linux.pvm/Linux.hdd")
    try pvDirectory(root, "Parallels/Linux.pvm")
    try Data(repeating: 3, count: 50).write(to: linuxHDD)

    try pvDirectory(root, "Parallels/NotAPVM")
    try Data("not a bundle".utf8).write(to: root.appendingPathComponent("Parallels/File.pvm"))
    let outsideVM = try pvDirectory(outside, "Linked.pvm/Linked.hdd")
    try Data(repeating: 4, count: 999).write(to: outsideVM.appendingPathComponent("big.bin"))
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Parallels/Linked.pvm"),
        withDestinationURL: outside.appendingPathComponent("Linked.pvm")
    )
    try pvDirectory(root, "Documents/Parallels/Mac.pvm")

    let report = ParallelsVMDiskAudit.scan(root: root)
    #expect(report.vms.map(\.path) == [
        "Documents/Parallels/Mac.pvm",
        "Parallels/Linux.pvm",
        "Parallels/Windows 11.pvm"
    ])
    #expect(report.vms.map(\.name) == ["Mac.pvm", "Linux.pvm", "Windows 11.pvm"])

    let mac = report.vms[0]
    #expect(mac.disks.isEmpty)
    let linux = report.vms[1]
    #expect(linux.disks.count == 1)
    #expect(linux.disks[0].path == "Parallels/Linux.pvm/Linux.hdd")
    #expect(linux.disks[0].isDirectory == false)
    #expect(linux.disks[0].logicalBytes == 50)
    #expect(linux.disks[0].isPartial == false)
    let windows = report.vms[2]
    #expect(windows.disks.count == 1)
    #expect(windows.disks[0].path == "Parallels/Windows 11.pvm/Windows 11.hdd")
    #expect(windows.disks[0].isDirectory)
    #expect(windows.disks[0].logicalBytes == 300)
    #expect(windows.disks[0].isPartial == false)

    #expect(report.incomplete.contains("跳过符号链接：Parallels/Linked.pvm"))
    let strings = pvAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(strings.allSatisfy { !$0.contains(outside.path) })
    #expect(ParallelsVMDiskAudit.note.contains("只读"))
    #expect(ParallelsVMDiskAudit.note.contains("未判定"))
    #expect(ParallelsVMDiskAudit.limitations.count == 2)
}

@Test func parallelsVMDiskAuditSkipsLinkedDisksHandlesBudgetAndLinkedRoots() throws {
    let fm = FileManager.default
    let root = try pvRoot("limits")
    let outside = try pvRoot("limits-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let vm = try pvDirectory(root, "Parallels/VM.pvm")
    let outsideHDD = try pvDirectory(outside, "Outside.hdd")
    try Data(repeating: 1, count: 999).write(to: outsideHDD.appendingPathComponent("secret.bin"))
    try fm.createSymbolicLink(
        at: vm.appendingPathComponent("Link.hdd"),
        withDestinationURL: outsideHDD
    )
    let realHDD = try pvDirectory(root, "Parallels/VM.pvm/Real.hdd")
    try Data(repeating: 2, count: 10).write(to: realHDD.appendingPathComponent("real.bin"))
    let outsideBig = outside.appendingPathComponent("big.bin")
    try Data(repeating: 3, count: 888).write(to: outsideBig)
    try fm.createSymbolicLink(at: realHDD.appendingPathComponent("link.bin"), withDestinationURL: outsideBig)

    let report = ParallelsVMDiskAudit.scan(root: root)
    #expect(report.vms.count == 1)
    #expect(report.vms[0].disks.map(\.path) == ["Parallels/VM.pvm/Real.hdd"])
    let disk = report.vms[0].disks[0]
    #expect(disk.logicalBytes == 10)
    #expect(disk.isPartial)
    #expect(disk.note?.contains("符号链接") == true)
    #expect(report.incomplete.contains("跳过符号链接：Parallels/VM.pvm/Link.hdd"))
    let strings = pvAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(outside.path) })

    // 条目上限。
    let limitRoot = try pvRoot("entrylimit")
    defer { try? fm.removeItem(at: limitRoot) }
    let limitVM = try pvDirectory(limitRoot, "Parallels/VM.pvm")
    try Data(repeating: 1, count: 1).write(to: limitVM.appendingPathComponent("One.hdd"))
    try Data(repeating: 2, count: 2).write(to: limitVM.appendingPathComponent("Two.hdd"))
    let limited = ParallelsVMDiskAudit.scan(root: limitRoot, entryLimit: 1)
    #expect(limited.vms.count == 1)
    #expect(limited.vms[0].disks.isEmpty)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    let zero = ParallelsVMDiskAudit.scan(root: limitRoot, deadlineSeconds: 0)
    #expect(zero.vms.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })

    // 根目录为符号链接：不跟随。
    let linkedRoot = try pvRoot("linked-root")
    defer { try? fm.removeItem(at: linkedRoot) }
    let outsideRoot = try pvDirectory(outside, "Parallels/Outside.pvm/Outside.hdd")
    try Data(repeating: 5, count: 77).write(to: outsideRoot.appendingPathComponent("x.bin"))
    try fm.createSymbolicLink(
        at: linkedRoot.appendingPathComponent("Parallels"),
        withDestinationURL: outside.appendingPathComponent("Parallels")
    )
    let linked = ParallelsVMDiskAudit.scan(root: linkedRoot)
    #expect(linked.vms.isEmpty)
    #expect(linked.incomplete.contains("跳过符号链接或非目录：Parallels"))

    // 两个默认根都不存在：干净空结果。
    let emptyRoot = try pvRoot("empty")
    defer { try? fm.removeItem(at: emptyRoot) }
    #expect(ParallelsVMDiskAudit.scan(root: emptyRoot) == ParallelsVMDiskAudit.Report(vms: [], incomplete: []))
}
