import Darwin
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func embeddedDirectoryStreamDoesNotOwnBorrowedDescriptor() throws {
    try checkStartupStreamOwnership()
}
#endif

func checkStartupStreamOwnership() throws {
    enum Failure: Error { case openFailed, closedBorrowedDescriptor, streamDescriptorFlags, failedStreamClosedOriginal }
    let dir = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard dir >= 0 else { throw Failure.openFailed }
    defer { close(dir) }
    guard let stream = StartupBundleInventory.directoryStream(borrowing: dir) else { throw Failure.openFailed }
    let streamFlags = fcntl(dirfd(stream), F_GETFD)
    closedir(stream)
    guard streamFlags >= 0, streamFlags & FD_CLOEXEC != 0 else { throw Failure.streamDescriptorFlags }
    guard fcntl(dir, F_GETFD) >= 0 else { throw Failure.closedBorrowedDescriptor }
    let regularFile = open("/dev/null", O_RDONLY | O_CLOEXEC)
    guard regularFile >= 0 else { throw Failure.openFailed }
    defer { close(regularFile) }
    if let invalidStream = StartupBundleInventory.directoryStream(borrowing: regularFile) {
        closedir(invalidStream)
        throw Failure.failedStreamClosedOriginal
    }
    guard fcntl(regularFile, F_GETFD) >= 0 else { throw Failure.failedStreamClosedOriginal }
}
