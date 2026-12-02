import ImageIO
import XCTest
@testable import OrchestratorWeather

/// A painting `SceneContext` asks for and doesn't find falls back silently
/// (to the clear-sky painting, or to the drawn landscape), so a renamed or
/// missing file in `Resources/Paintings` would never show as an error.
final class ScenePaintingsTests: XCTestCase {
    func testEveryPaintingASceneCanAskForIsInTheFolder() {
        var asked = Set<String>()
        for season in SceneContext.Season.allCases {
            for phase in SceneContext.Phase.allCases {
                for kind in WeatherCondition.Kind.allCases {
                    for freezing in [false, true] {
                        let context = SceneContext(season: season, phase: phase, kind: kind,
                                                   snowyGround: false, freezing: freezing)
                        asked.insert(context.assetName)
                        if let weather = context.weatherAssetName { asked.insert(weather) }
                    }
                }
            }
        }
        XCTAssertEqual(asked.count, 72)
        for name in asked.sorted() {
            guard let url = ScenePaintings.url(named: name) else {
                XCTFail("no painting for \(name)"); continue
            }
            // The page's framing and `PaintedWeather`'s horizon assume 1:2.
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            XCTAssertTrue(width > 0 && height == width * 2, "\(name) is \(width)×\(height), not 1:2")
        }
    }
}
