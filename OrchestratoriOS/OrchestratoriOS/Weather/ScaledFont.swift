import SwiftUI

/// The iPhone's side of the shared weather views' `.scaledFont(...)`
/// (`Sources/OrchestratorWeather`). On the Mac it is OrchestratorUI's,
/// which follows the app's text scale (⇧⌘+ / ⇧⌘−); the iPhone has Dynamic
/// Type, so here it is plain `.font(...)` and the views look as they always
/// did. `AppFont` is `Font`, so `.caption2.weight(.bold)` and
/// `.system(size: 34, weight: .medium)` mean the same on both.
typealias AppFont = Font

extension View {
    func scaledFont(_ font: AppFont?) -> some View {
        self.font(font)
    }
}
