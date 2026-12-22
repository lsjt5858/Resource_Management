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
            let first = try #require(texture.frame(atPhase: 0)?.dataProvider?.data)
            let quarter = try #require(texture.frame(atPhase: 0.25)?.dataProvider?.data)
            #expect((first as Data) != (quarter as Data))
            #expect(texture.frame(atPhase: .nan) == nil)
        }
    }
    for surface in PlanetSurface.allCases {
        let texture = try #require(surface.bundledTexture)
        let first = try #require(texture.frame(atPhase: 0))
        let quarter = try #require(texture.frame(atPhase: 0.25))
        #expect(first.width == 192 && first.height == 192)
        let a = try #require(first.dataProvider?.data)
        let b = try #require(quarter.dataProvider?.data)
        #expect((a as Data) != (b as Data))
        // Each display tick must move the sampling grid by a fraction of a degree.
        // A fixed sprite atlas cannot produce a new bitmap between its frames.
        let tick = 1.0 / Double(120 * Int(PlanetRotation.period))
        let early = try #require(texture.frame(atPhase: tick)?.dataProvider?.data)
        let later = try #require(texture.frame(atPhase: tick * 2)?.dataProvider?.data)
        #expect((a as Data) != (early as Data))
        #expect((early as Data) != (later as Data))
        let wrap = try #require(texture.frame(atPhase: 1)?.dataProvider?.data)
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
