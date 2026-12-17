import AppKit
import SwiftUI
import Testing
import Vision
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct AIReviewIntegrationTests {
    @Test func previewPageRendersAllSectionsOffscreen() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)
        let size = CGSize(width: 900, height: 1400)
        let host = NSHostingView(rootView: AIReviewPage(preview: true)
            .environment(\.colorScheme, .dark)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let cg = try #require(rep.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: cg).perform([request])
        let text = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string.filter { !$0.isWhitespace } }
            .joined(separator: "\n")
        #expect(text.contains("AI数据审查"), "\(text)")
        #expect(text.contains("按保留期列出会话"), "\(text)")
        #expect(text.contains("找不到项目文件夹的对话"), "\(text)")
        #expect(AISessionRetentionView.sampleReport.candidates.isEmpty == false)
    }

    @Test func localCleanupReviewPreviewRendersBothSectionsOffscreen() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let size = CGSize(width: 900, height: 900)
        let host = NSHostingView(rootView: LocalCleanupReviewPage(preview: true)
            .environment(\.colorScheme, .dark)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let cg = try #require(rep.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: cg).perform([request])
        let text = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string.filter { !$0.isWhitespace } }
            .joined(separator: "\n")
        #expect(text.contains("清理与回收只读检查"), "\(text)")
        #expect(text.contains("废纸篓") && text.contains("只读"), "\(text)")
        #expect(TrashReviewF006View.sampleReport.sources.isEmpty == false)
    }
}
