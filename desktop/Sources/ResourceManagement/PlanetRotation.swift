import CoreGraphics
import Foundation
import ImageIO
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

/// Samples the installed equirectangular texture with a fixed light and silhouette.
/// Projection is computed once; every display frame only shifts longitude and
/// samples the decoded texture bilinearly, so rotation is continuous rather than
/// stepping through a fixed sprite atlas.
@MainActor final class MolePlanetTexture {
    private static let width = 768, height = 384, side = 192
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let byteOrder = CGBitmapInfo.byteOrder32Big.rawValue
    private static let fractionScale = 256
    private static let wrap = UInt32(width * fractionScale)

    private struct Sample {
        let u: UInt32
        let row0: UInt32
        let row1: UInt32
        let target: UInt32
        let fy: UInt32
        let light: UInt32
    }

    private static let samples: [Sample] = makeSamples()

    private static func makeSamples() -> [Sample] {
        let side = MolePlanetTexture.side
        let width = MolePlanetTexture.width
        let height = MolePlanetTexture.height
        let fractionScale = MolePlanetTexture.fractionScale
        let wrap = MolePlanetTexture.wrap
        let tilt = 0.14
        let c = cos(tilt)
        let s = sin(tilt)
        let pi = Double.pi
        var result: [Sample] = []
        result.reserveCapacity(side * side)
        for index in 0..<(side * side) {
            let column = index % side
            let row = index / side
            let x: Double = 2 * (Double(column) + 0.5) / Double(side) - 1
            let y: Double = 1 - 2 * (Double(row) + 0.5) / Double(side)
            let r: Double = x * x + y * y
            guard r < 1 else { continue }
            let z: Double = sqrt(1 - r)
            let up: Double = y * c + z * s
            let angle: Double = atan2(x, z * c - y * s)
            let normalizedU: Double = 0.5 + angle / (2 * pi)
            let u: Double = normalizedU * Double(width)
            let latitude: Double = asin(min(1.0, max(-1.0, up)))
            let normalizedV: Double = 0.5 - latitude / pi
            let v: Double = normalizedV * Double(height) - 0.5
            let y0: Int = max(0, min(height - 1, Int(v)))
            let y1: Int = min(height - 1, y0 + 1)
            let yFraction: Double = max(0.0, min(1.0, v - Double(y0)))
            let fy: UInt32 = UInt32(yFraction * Double(fractionScale))
            // Soft directional lighting; do not impose dark procedural patterns.
            let dot: Double = -0.38 * x + 0.36 * y + 0.85 * z
            let illumination: Double = 0.64 + 0.36 * max(0.0, dot)
            let light: UInt32 = UInt32(illumination * Double(fractionScale))
            let uScaled: Double = (u * Double(fractionScale)).rounded()
            let wrappedU: Double = uScaled.truncatingRemainder(dividingBy: Double(wrap))
            let uValue: Double = wrappedU < 0 ? wrappedU + Double(wrap) : wrappedU
            let target = UInt32((row * side + column) * 4)
            result.append(Sample(
                u: UInt32(uValue), row0: UInt32(y0 * width), row1: UInt32(y1 * width),
                target: target, fy: fy, light: light
            ))
        }
        return result
    }

    private let pixels: Data

    init?(image: CGImage) {
        let width = Self.width, height = Self.height
        var pixels = Data(count: width * height * 4)
        let decoded = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.space,
                                          bitmapInfo: Self.byteOrder | CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard decoded else { return nil }
        self.pixels = pixels
    }

    /// `phase` is measured in turns: 0 and 1 show the same longitude, and any
    /// fractional value produces its own sampling offset instead of snapping to
    /// one of a fixed number of pre-rendered frames.
    func frame(atPhase phase: Double) -> CGImage? {
        guard phase.isFinite else { return nil }
        let normalized = phase - phase.rounded(.down)
        let shift = UInt32((normalized * Double(Self.wrap)).rounded()) % Self.wrap
        return render(shift: shift)
    }

    private func render(shift: UInt32) -> CGImage? {
        let side = Self.side, width = Self.width, wrap = Self.wrap
        var frame = Data(count: side * side * 4)
        let samples = Self.samples
        pixels.withUnsafeBytes { source in
            frame.withUnsafeMutableBytes { destination in
                guard let src = source.bindMemory(to: UInt8.self).baseAddress,
                      let dst = destination.bindMemory(to: UInt8.self).baseAddress else { return }
                samples.withUnsafeBufferPointer { list in
                    var n = 0
                    while n < list.count {
                        let sample = list[n]
                        var u = sample.u + shift
                        if u >= wrap { u -= wrap }
                        let x0 = Int(u >> 8)
                        let fx = Int(u & 255)
                        let x1 = x0 + 1 == width ? 0 : x0 + 1
                        let r0 = Int(sample.row0), r1 = Int(sample.row1), fy = Int(sample.fy)
                        let a = (r0 + x0) * 4, b = (r0 + x1) * 4, c = (r1 + x0) * 4, d = (r1 + x1) * 4
                        let y0w = 256 - fy
                        let w00 = y0w * (256 - fx), w01 = y0w * fx
                        let w10 = fy * (256 - fx), w11 = fy * fx
                        let base = Int(sample.target), light = Int(sample.light)
                        let r = (((Int(src[a]) * w00 + Int(src[b]) * w01 + Int(src[c]) * w10 + Int(src[d]) * w11) >> 16) * light) >> 8
                        let g = (((Int(src[a + 1]) * w00 + Int(src[b + 1]) * w01 + Int(src[c + 1]) * w10 + Int(src[d + 1]) * w11) >> 16) * light) >> 8
                        let bl = (((Int(src[a + 2]) * w00 + Int(src[b + 2]) * w01 + Int(src[c + 2]) * w10 + Int(src[d + 2]) * w11) >> 16) * light) >> 8
                        dst[base] = UInt8(r > 255 ? 255 : r)
                        dst[base + 1] = UInt8(g > 255 ? 255 : g)
                        dst[base + 2] = UInt8(bl > 255 ? 255 : bl)
                        dst[base + 3] = 255
                        n += 1
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: frame as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: Self.space,
                                  bitmapInfo: CGBitmapInfo(rawValue: Self.byteOrder | CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return image
    }
}

struct PlanetRotation: View {
    let texture: MolePlanetTexture?
    let still: CGImage?
    var previewPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dashboardDecorationVisible) private var decorationVisible

    /// Seconds for one full turn of the visible surface.
    static let period: TimeInterval = 30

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
        let frame = texture?.frame(atPhase: Self.phase(at: seconds)) ?? still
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
