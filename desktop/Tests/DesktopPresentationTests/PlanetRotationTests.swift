import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor @Test func planetTexturesRotateContinuouslyAtDisplayRefresh() throws {
    let pages: [DesktopPage] = [.clean, .ai, .apps, .optimize, .disk, .status]
    #expect(pages.map { PlanetSurface(page: $0) } == [.earth, .moon, .mars, .mercury, .jupiter, .sun])
    let missing = URL(fileURLWithPath: "/dev/null/Mole.app", isDirectory: true)
    #expect(MolePlanetArtwork(surface: .mars, app: missing) == nil)
    if ProcessInfo.processInfo.environment["RESOURCE_VERIFY_INSTALLED_MOLE"] == "1" {
        for surface in PlanetSurface.allCases {
            let artwork = try #require(surface.artwork)
            let still = try #require(artwork.still)
            #expect(still.width == 488 && still.height == 488)
            let texture = try #require(artwork.texture)
            let first = try #require(texture.frame(atPhase: 0, pixelSide: 488)?.dataProvider?.data)
            let quarter = try #require(texture.frame(atPhase: 0.25, pixelSide: 488)?.dataProvider?.data)
            #expect((first as Data) != (quarter as Data))
            #expect(texture.frame(atPhase: .nan, pixelSide: 488) == nil)
        }
    }
    for surface in PlanetSurface.allCases {
        let texture = try #require(surface.bundledTexture)
        let side = PlanetRotation.pixelSide(diameter: 72, displayScale: 2)
        let first = try #require(texture.frame(atPhase: 0, pixelSide: side))
        let quarter = try #require(texture.frame(atPhase: 0.25, pixelSide: side))
        #expect(first.width == 144 && first.height == 144)
        let a = try #require(first.dataProvider?.data)
        let b = try #require(quarter.dataProvider?.data)
        #expect((a as Data) != (b as Data))
        // Each display tick must move the sampling grid by a fraction of a degree.
        // A fixed sprite atlas cannot produce a new bitmap between its frames.
        let tick = 1.0 / Double(120 * Int(PlanetRotation.period))
        let early = try #require(texture.frame(atPhase: tick, pixelSide: side)?.dataProvider?.data)
        let later = try #require(texture.frame(atPhase: tick * 2, pixelSide: side)?.dataProvider?.data)
        #expect((a as Data) != (early as Data))
        #expect((early as Data) != (later as Data))
        let wrap = try #require(texture.frame(atPhase: 1, pixelSide: side)?.dataProvider?.data)
        #expect((a as Data) == (wrap as Data))
    }
    #expect(PlanetRotation.phase(at: 0) == 0)
    #expect(PlanetRotation.phase(at: PlanetRotation.period / 4) == 0.25)
    #expect(PlanetRotation.phase(at: PlanetRotation.period) == 0)
    #expect(PlanetRotation.phase(at: -PlanetRotation.period / 4) == 0.75)
    #expect(PlanetRotation.phase(at: .nan) == 0)
    #expect(PlanetRotation.phase(at: 1.0 / 120) > 0 && PlanetRotation.phase(at: 1.0 / 120) < 0.001)
    #expect(PlanetRotation.fixedPhase(reduceMotion: false, scenePhase: .active) == nil)
    #expect(PlanetRotation.fixedPhase(reduceMotion: true, scenePhase: .active) == 0)
    #expect(PlanetRotation.fixedPhase(reduceMotion: false, scenePhase: .background) == 0)
    #expect(PlanetRotation.fixedPhase(reduceMotion: false, scenePhase: .active, decorationVisible: false) == 0)

    // SwiftUI render of the real centerpiece: test that phase changes visible pixels,
    // not merely the index or bytes in the texture. The center and circle stay fixed.
    let dark = DashboardTheme.background(.apps)
    func render(_ phase: Double) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: DashboardCenterpiece(page: .apps, diameter: 140, previewPhase: phase)
            .frame(width: 180, height: 180).background(dark))
        let img = try #require(renderer.cgImage)
        return NSBitmapImageRep(cgImage: img)
    }
    let first = try render(0), quarter = try render(PlanetRotation.period / 4), wrap = try render(PlanetRotation.period)
    func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> CGFloat {
        var largest: CGFloat = 0
        for y in [40, 65, 90, 115, 140] {
            for x in [40, 65, 90, 115, 140] {
                let one = try #require(a.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let two = try #require(b.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                largest = max(largest, abs(one.redComponent - two.redComponent),
                              abs(one.greenComponent - two.greenComponent), abs(one.blueComponent - two.blueComponent))
            }
        }
        return largest
    }
    // Offscreen rasterization can dither by a single color level across draws.
    #expect(try difference(first, quarter) > 0.07)
    #expect(try difference(first, wrap) < 0.012)
    #expect(first.colorAt(x: 5, y: 5) == quarter.colorAt(x: 5, y: 5))
}

@MainActor @Test func retinaPlanetFramesRetainEnoughDetailForTheHomepage() throws {
    let usingMole = ProcessInfo.processInfo.environment["RESOURCE_VERIFY_INSTALLED_MOLE"] == "1"
    for p: DesktopPage in [.clean, .ai, .apps, .optimize, .disk, .status] {
        let surface = PlanetSurface(page: p)
        let artwork = usingMole ? try #require(surface.artwork) : nil
        let texture = try #require(artwork?.texture ?? surface.bundledTexture)
        let frame = try #require(texture.frame(atPhase: 0.25, pixelSide: PlanetRotation.pixelSide(diameter: 244, displayScale: 2)))
        #expect(frame.width >= 488 && frame.height >= 488, "\(surface): a 244 pt Retina globe must not enlarge a low-resolution frame")
        if let dir = ProcessInfo.processInfo.environment["RESOURCE_PLANET_CAPTURES"] {
            let planet = DashboardCenterpiece(page: p, diameter: 244, previewPhase: PlanetRotation.period / 4)
                .frame(width: 270, height: 270).background(DashboardTheme.background(p))
                .environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: planet)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(surface.rawValue + ".png"))
        }
    }
}

@MainActor @Test func nativePlanetTexturePreservesFineMeridiansInsteadOfUpscalingABlurredImage() throws {
    // Thin alternating bands survive at the center of a Retina globe at this
    // spatial frequency, but not a 768px source behind a 192px destination.
    let w = 4096, h = 64
    var bytes = [UInt8](repeating: 255, count: w*h*4)
    for y in 0..<h {
        for x in 0..<w where x % 16 < 8 {
            let i = (y*w+x)*4
            bytes[i] = 0; bytes[i+1] = 0; bytes[i+2] = 0
        }
    }
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let img = try #require(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let texture = try #require(MolePlanetTexture(image: img))
    #expect(texture.width == w && texture.height == h)
    let side = PlanetRotation.pixelSide(diameter: 244, displayScale: 2)
    let frame = try #require(texture.frame(atPhase: 0, pixelSide: side))
    let data = try #require(frame.dataProvider?.data) as Data
    let centerRow = side / 2
    let red = (side/2-80..<side/2+80).map { Int(data[(centerRow*side + $0)*4]) }
    let peaks = red.filter { $0 > 205 }.count, troughs = red.filter { $0 < 25 }.count
    #expect(peaks > 45 && troughs > 45, "Native equatorial bands must retain contrast.")
    let crossings = zip(red, red.dropFirst()).filter { ($0.0 > 115) != ($0.1 > 115) }.count
    #expect((50...60).contains(crossings), "Upsampling a small globe cannot recover these meridians.")
    #expect(PlanetRotation.pixelSide(diameter: 39.04, displayScale: 2) == 79)
    #expect(PlanetRotation.pixelSide(diameter: 244, displayScale: 1) == 244)
    #expect(texture.frame(atPhase: 1, pixelSide: 0) == nil)
    #expect(texture.frame(atPhase: 0, pixelSide: 1025) == nil)
}

@MainActor @Test func cleanHomeShowsTheTwoPlanetSizesInANativeRetinaWindow() async throws {
    let app = NSApplication.shared
    if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
    let suite = "ResourceManagement.Planets.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let rect = CGRect(x: 0, y: 0, width: 1200, height: 768)
    let root = Dashboard(exclusionPreferences: .init(defaults: defaults), initialPage: .clean, preview: true)
        .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "zh_CN"))
        .environment(\.scenePhase, .active)
        .environment(\.displayScale, 2).preferredColorScheme(.dark).frame(width: rect.width, height: rect.height)
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua); window.contentView = host
    defer { window.contentView = nil }
    host.frame = rect; host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: rect))
    host.cacheDisplay(in: rect, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(!window.isVisible && png.count > 80_000)
    if let dir = ProcessInfo.processInfo.environment["RESOURCE_PLANET_CAPTURES"] {
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("clean-home.png"))
    }
}
