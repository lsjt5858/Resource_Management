import CoreGraphics
import Foundation
import ImageIO
import PlanetRaster
import ResourceCore
import SwiftUI

/// The visible surface rotates in longitude; the terminator and silhouette stay still.
/// Replace a surface here to update all of its appearances, without changing page UI.
enum PlanetSurface: String, CaseIterable {
    case earth, moon, mars, mercury, jupiter, sun

    init(page: DesktopPage) {
        switch page {
        case .clean: self = .earth
        case .ai: self = .moon
        case .apps, .updates, .startup: self = .mars
        case .disk: self = .jupiter
        case .status: self = .sun
        default: self = .mercury
        }
    }

    @MainActor private static var artworkBySurface: [Self: MolePlanetArtwork] = [:]
    @MainActor private static var missingSurfaces: Set<Self> = []
    static let installedMole = URL(fileURLWithPath: "/Applications/Mole.app", isDirectory: true)

    @MainActor var artwork: MolePlanetArtwork? {
        if Self.missingSurfaces.contains(self) { return nil }
        if let stored = Self.artworkBySurface[self] { return stored }
        guard let loaded = MolePlanetArtwork(surface: self, app: Self.installedMole) else {
            Self.missingSurfaces.insert(self)
            return nil
        }
        Self.artworkBySurface[self] = loaded
        return loaded
    }

    @MainActor private static var bundledBySurface: [Self: MolePlanetTexture] = [:]
    @MainActor private static var missingBundled: Set<Self> = []
    private final class ResourceAnchor: NSObject {}

    /// Equirectangular fallback shipped with this client, used only when the
    /// installed Mole artwork is absent. Nothing is copied from Mole.app.
    @MainActor var bundledTexture: MolePlanetTexture? {
        if Self.missingBundled.contains(self) { return nil }
        if let stored = Self.bundledBySurface[self] { return stored }
        guard let image = Self.bundledImage(named: bundledName),
              let loaded = MolePlanetTexture(image: image) else {
            Self.missingBundled.insert(self)
            return nil
        }
        Self.bundledBySurface[self] = loaded
        return loaded
    }

    private var bundledName: String {
        switch self {
        case .earth: "PlanetEarth"
        case .moon: "PlanetMoon"
        case .mars: "PlanetMars"
        case .mercury: "PlanetSlate"
        case .jupiter, .sun: "PlanetGiant"
        }
    }

    @MainActor private static func bundledImage(named name: String) -> CGImage? {
        // Installed SwiftPM resources live in Contents/Resources. An XCTest
        // bundle can also have the SwiftPM resource bundle beside the test bundle.
        let bases = [Bundle.main.resourceURL, Bundle.main.bundleURL,
                     Bundle.main.executableURL?.deletingLastPathComponent(),
                     Bundle(for: ResourceAnchor.self).bundleURL.deletingLastPathComponent()]
        return bases.compactMap({ $0 }).lazy.compactMap { base -> CGImage? in
            let url = base.appendingPathComponent("ResourceManagement_ResourceManagement.bundle/\(name).jpg")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }.first
    }
}

/// Read existing artwork in place. Nothing from Mole is written or added to our bundle.
@MainActor struct MolePlanetArtwork {
    let texture: MolePlanetTexture?
    let still: CGImage?

    init?(surface: PlanetSurface, app: URL) {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.tw93.MoleApp",
              let root = bundle.resourceURL else { return nil }
        func image(_ filename: String) -> CGImage? {
            let url = root.appendingPathComponent(filename)
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        texture = image("\(surface.rawValue).jpg").flatMap { MolePlanetTexture(image: $0) }
        still = image("planet-static-\(surface.rawValue).png").flatMap { png in
            // All reference stills of this size have a centered 488px globe.
            guard png.width == 720, png.height == 720 else { return png }
            return png.cropping(to: CGRect(x: 116, y: 116, width: 488, height: 488))
        }
        guard texture != nil || still != nil else { return nil }
    }
}

/// Keep the decoded source at its native dimensions. Each view requests only
/// the number of destination pixels that its globe occupies on this display.
@MainActor final class MolePlanetTexture {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let byteOrder = CGBitmapInfo.byteOrder32Big.rawValue

    private final class Projection {
        let map: OpaquePointer
        init?(side: Int, width: Int, height: Int) {
            guard let map = RMPlanetMapCreate(Int32(side), Int32(width), Int32(height)) else { return nil }
            self.map = map
        }
        deinit { RMPlanetMapDestroy(map) }
    }

    // Share geometry for equal source/output sizes across views. Live window
    // resizing must not retain an unbounded collection of destination maps.
    private static let projections: NSCache<NSString, Projection> = {
        let cache = NSCache<NSString, Projection>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 12
        return cache
    }()

    let width: Int, height: Int
    private let pixels: Data
    init?(image: CGImage) {
        let w = image.width, h = image.height
        guard (1...8192).contains(w), (2...8192).contains(h), w*h <= 16_777_216 else { return nil }
        var pixels = Data(count: w*h*4)
        let decoded = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w*4, space: Self.space,
                                          bitmapInfo: Self.byteOrder | CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard decoded else { return nil }
        width = w; height = h; self.pixels = pixels
    }

    func frame(atPhase phase: Double, pixelSide side: Int) -> CGImage? {
        guard phase.isFinite, (1...1024).contains(side) else { return nil }
        let key = "\(width)x\(height)/\(side)" as NSString
        let projection: Projection
        if let cached = Self.projections.object(forKey: key) { projection = cached }
        else {
            guard let map = Projection(side: side, width: width, height: height) else { return nil }
            projection = map
            Self.projections.setObject(map, forKey: key, cost: side*side*16)
        }
        var frame = Data(count: side*side*4)
        pixels.withUnsafeBytes { source in
            frame.withUnsafeMutableBytes { dest in
                RMPlanetMapDraw(projection.map, source.bindMemory(to: UInt8.self).baseAddress,
                                phase, dest.bindMemory(to: UInt8.self).baseAddress)
            }
        }
        guard let provider = CGDataProvider(data: frame as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side*4,
                       space: Self.space,
                       bitmapInfo: CGBitmapInfo(rawValue: Self.byteOrder | CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct PlanetRotation: View {
    let texture: MolePlanetTexture?
    let still: CGImage?
    let renderDiameter: CGFloat
    var previewPhase: Double? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dashboardDecorationVisible) private var decorationVisible

    /// Seconds for one full turn of the visible surface.
    static let period: TimeInterval = 30

    static func pixelSide(diameter: CGFloat, displayScale: CGFloat) -> Int {
        let pixels = diameter * displayScale
        guard pixels.isFinite, pixels > 0 else { return 1 }
        return Int(min(1024, ceil(pixels)))
    }

    /// Fractional turns in 0..<1. Display ticks feed this continuously, so a
    /// frame differs at the display refresh cadence rather than per sprite.
    static func phase(at seconds: TimeInterval) -> Double {
        guard seconds.isFinite else { return 0 }
        let turns = seconds / period
        return turns - turns.rounded(.down)
    }

    static func fixedPhase(reduceMotion: Bool, scenePhase: ScenePhase, decorationVisible: Bool = true) -> Double? {
        reduceMotion || scenePhase != .active || !decorationVisible ? 0 : nil
    }

    private var restingPhase: Double? {
        Self.fixedPhase(reduceMotion: reduceMotion, scenePhase: scenePhase, decorationVisible: decorationVisible)
    }

    var body: some View {
        if let phase = previewPhase {
            surface(seconds: phase)
        } else if let still, texture == nil || restingPhase != nil {
            Image(decorative: still, scale: 1).resizable().interpolation(.high)
                .clipShape(Circle()).accessibilityHidden(true).allowsHitTesting(false)
        } else if let phase = restingPhase {
            surface(seconds: phase)
        } else {
            // Follow the display refresh rate like Mole Mac's planet scene; the
            // old 20 Hz, 64-frame crossfade made the surface move in coarse steps.
            TimelineView(.animation) { tick in
                surface(seconds: tick.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func surface(seconds: Double) -> some View {
        let side = Self.pixelSide(diameter: renderDiameter, displayScale: displayScale)
        let frame = texture?.frame(atPhase: Self.phase(at: seconds), pixelSide: side) ?? still
        return Canvas { gfx, size in
            if let frame {
                gfx.draw(Image(decorative: frame, scale: 1), in: CGRect(origin: .zero, size: size))
            }
        }
        .clipShape(Circle())
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
