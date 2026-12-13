import ApplicationServices
import Testing
@testable import ResourceManagement

@Suite struct PermissionStatusF074Tests {
    @Test(arguments: [true, false])
    func onlyAccessibilityUsesTheCurrentProcessTrustResult(_ trusted: Bool) {
        let status = PermissionStatusF074.read(preview: false, accessibilityTrust: { trusted })

        #expect(status.evidence(for: .accessibility) == (trusted ? .trusted : .notTrusted))
        for scope in [PermissionScopeF074.fullDiskAccess, .finderAutomation, .appManagement, .administrator] {
            #expect(status.evidence(for: scope) == .unverified)
        }
    }

    @Test func initialStatusDoesNotImplyPermissionHasBeenDenied() {
        let status = PermissionStatusF074()
        #expect(PermissionScopeF074.allCases.allSatisfy { status.evidence(for: $0) == .unverified })
    }

    @Test func previewUsesAFixtureWithoutProbingTrust() {
        let status = PermissionStatusF074.read(preview: true) {
            Issue.record("Preview must not query macOS")
            return true
        }
        #expect(status.evidence(for: .accessibility) == .notTrusted)
        #expect(status.evidence(for: .fullDiskAccess) == .unverified)
    }

    @Test func defaultProbeAgreesWithReadOnlyAccessibilityAPI() {
        let expected: PermissionEvidenceF074 = AXIsProcessTrusted() ? .trusted : .notTrusted
        #expect(PermissionStatusF074.read(preview: false).evidence(for: .accessibility) == expected)
    }
}
